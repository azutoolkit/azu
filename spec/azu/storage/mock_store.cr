require "../../../src/azu/storage/s3"
require "../../../src/azu/storage/gcs"

# The part of the S3 protocol storage uses, which Google's XML API shares. It checks what a real one checks: the
# signature, both digests of the body, that the parts of an upload are the ones it has, and their least size.
class MockStore
  MIN_PART = 5 * 1024 * 1024

  getter files = {} of String => {String, Bytes}
  getter uploads = {} of String => Hash(Int32, Bytes)
  getter requests = [] of String
  # Answered instead of the next requests, in order: a status and a body.
  getter failures = Deque({Int32, String}).new
  # Bodies are counted and forgotten.
  property? discard = false
  property received = 0_i64
  # A GET gives this many zeros.
  property huge : Int64?
  # Says it will send more than it does.
  property? cut = false
  # Answers a completion with the status 200 and an error.
  property? fail_completion = false

  def initialize(@vendor : String, @prefix : String, &@authorize : HTTP::Request, String -> String)
    @server = HTTP::Server.new { |context| handle(context) }
    @port = @server.bind_tcp("127.0.0.1", 0).port
  end

  def origin : String
    "http://127.0.0.1:#{@port}"
  end

  def run(& : String ->) : Nil
    spawn { @server.listen }
    Fiber.yield
    yield origin
  ensure
    @server.close
  end

  private def handle(context) : Nil
    request, response = context.request, context.response
    key = request.path.lchop(@prefix).lchop('/')
    @requests << "#{request.method} #{request.query_params.map(&.first).reject(&.starts_with?("X-")).join(',')}".strip
    body = read(request)
    if failure = @failures.shift?
      response.status_code = failure[0]
      return response.print failure[1]
    end
    if refusal = refusal(request, body)
      return refuse(response, 403, refusal)
    end
    request.query_params.has_key?("uploads") || request.query_params.has_key?("uploadId") ? multipart(request, response, key, body) : object(request, response, key, body)
  end

  private def read(request) : Bytes
    io = request.body || return Bytes.empty
    unless discard?
      return io.getb_to_end.tap { |bytes| @received += bytes.size }
    end
    buffer = Bytes.new(65_536)
    while (count = io.read(buffer)) > 0
      @received += count
    end
    Bytes.empty
  end

  private def refusal(request, body) : String?
    if request.query_params.has_key?("X-#{@vendor}-Signature")
      return presigned_refusal(request, body)
    end
    headers = request.headers.dup
    given = headers["Authorization"]? || return "AccessDenied"
    return "BadDigest" if !discard? && headers["X-#{@vendor}-Content-Sha256"]? != Digest::SHA256.hexdigest(body)
    return "BadDigest" if !discard? && headers["Content-MD5"]?.try { |md5| md5 != Azu::Storage.checksum(body) }
    "SignatureDoesNotMatch" unless @authorize.call(request, given) == given
  end

  # Whether what was signed was sent is all a presigned request can be asked here; the signature itself is AWS's and
  # Google's own examples in the cloud specs.
  private def presigned_refusal(request, body) : String?
    names = request.query_params["X-#{@vendor}-SignedHeaders"].split(';')
    return "AccessDenied" unless names.all? { |name| request.headers.has_key?(name) }
    "BadDigest" if request.headers["Content-MD5"]?.try { |md5| md5 != Azu::Storage.checksum(body) }
  end

  private def object(request, response, key, body) : Nil
    if (size = huge) && request.method == "GET"
      response.content_length = size
      zeros = Bytes.new(65_536)
      return (size // zeros.size).times { response.write(zeros) }
    end
    case request.method
    when "PUT"    then @files[key] = {request.headers["Content-Type"], body}
    when "DELETE" then @files.delete(key) ? (response.status_code = 204) : refuse(response, 404, "NoSuchKey")
    else
      file = @files[key]? || return refuse(response, 404, "NoSuchKey", request.method == "HEAD")
      give(request, response, file)
    end
  end

  private def give(request, response, file) : Nil
    type, content = file
    response.content_type = request.query_params["response-content-type"]? || type
    request.query_params["response-content-disposition"]?.try { |value| response.headers["Content-Disposition"] = value }
    if match = request.headers["Range"]?.try(&.match(/bytes=(\d+)-(\d+)/))
      response.status_code = 206
      content = content[match[1].to_i..match[2].to_i]
    end
    response.content_length = content.size + (cut? ? 10 : 0)
    response.write(content) unless request.method == "HEAD"
  end

  private def multipart(request, response, key, body) : Nil
    id = request.query_params["uploadId"]?
    return start(response) unless id
    parts = @uploads[id]? || return refuse(response, 404, "NoSuchUpload")
    case request.method
    when "PUT"
      number = request.query_params["partNumber"].to_i
      parts[number] = body
      response.headers["ETag"] = %("#{Digest::MD5.hexdigest(body)}")
    when "DELETE"
      @uploads.delete(id)
      response.status_code = 204
    when "POST" then complete(response, key, id, parts, String.new(body))
    end
  end

  private def start(response) : Nil
    id = "up/#{@uploads.size + 1}+="
    @uploads[id] = {} of Int32 => Bytes
    response.print "<InitiateMultipartUploadResult><UploadId>#{id}</UploadId></InitiateMultipartUploadResult>"
  end

  private def complete(response, key, id, parts, xml) : Nil
    return response.print("<Error><Code>InternalError</Code></Error>") if fail_completion?
    listed = xml.scan(/<PartNumber>(\d+)<\/PartNumber><ETag>&quot;(\w+)&quot;</).map { |match| {match[1].to_i, match[2]} }
    return refuse(response, 400, "InvalidPart") unless discard? || listed == parts.map { |number, body| {number, Digest::MD5.hexdigest(body)} }
    return refuse(response, 400, "EntityTooSmall") if !discard? && parts.values[0..-2].any? { |body| body.size < MIN_PART }
    whole = IO::Memory.new
    parts.each_value { |body| whole.write(body) }
    @files[key] = {"", whole.to_slice}
    @uploads.delete(id)
    response.print "<CompleteMultipartUploadResult/>"
  end

  private def refuse(response, status, code, silent = false) : Nil
    response.status_code = status
    response.print "<Error><Code>#{code}</Code><Message>secret detail</Message></Error>" unless silent
  end

  # The `Authorization` *signer* would write over the headers *given* says were signed.
  def self.again(signer : Azu::Cloud::Signer, vendor : String, origin : String, request : HTTP::Request, given : String) : String
    names = given.match!(/SignedHeaders=([^,]+)/)[1].split(';')
    headers = HTTP::Headers.new
    names.each { |name| headers[name] = request.headers[name] }
    time = Time.parse_utc(request.headers["X-#{vendor}-Date"], "%Y%m%dT%H%M%SZ")
    signer.sign(request.method, URI.parse("#{origin}#{request.resource}"), headers, request.headers["X-#{vendor}-Content-Sha256"], time)["Authorization"]
  end

  def self.s3(& : Azu::Storage::Service::S3, MockStore ->) : Nil
    credentials = Azu::Cloud::Credentials.new("AKID", "s3cret")
    signer = Azu::Cloud::SigV4.new(credentials, "auto", "s3")
    store = new("Amz", "/files") { |request, given| again(signer, "Amz", "http://#{request.headers["Host"]}", request, given) }
    store.run do |origin|
      service = Azu::Storage::Service::S3.new("files", "auto", credentials, origin)
      service.backoff = 1.millisecond
      yield service, store
    end
  end

  def self.gcs(account : Azu::Cloud::GoogleAccount, & : Azu::Storage::Service::GCS, MockStore ->) : Nil
    signer = Azu::Cloud::Goog4.new(account)
    store = new("Goog", "/files") { |request, given| again(signer, "Goog", "http://#{request.headers["Host"]}", request, given) }
    store.run do |origin|
      service = Azu::Storage::Service::GCS.new("files", account, origin)
      service.backoff = 1.millisecond
      yield service, store
    end
  end
end

module TestKey
  # Made once for the run: no private key belongs in a repository.
  class_getter pem : String { IO::Memory.new.tap { |io| Process.run("openssl", %w[genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048], output: io) }.to_s }
  class_getter account : Azu::Cloud::GoogleAccount { Azu::Cloud::GoogleAccount.new("app@project.iam.gserviceaccount.com", pem) }
end
