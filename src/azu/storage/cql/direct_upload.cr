module Azu
  module Storage
    # What a browser says about a file before it sends it to the service itself: the request of an endpoint of yours that
    # calls `Storage.direct_upload!`.
    struct DirectUploadRequest
      include Azu::Request

      getter filename : String
      getter byte_size : Int64
      # As `Storage.checksum`: the MD5 of the content in Base64.
      getter checksum : String
      getter content_type : String = ""

      validate filename, presence: true, size: 1..255
      validate byte_size, gte: 0_i64
      validate checksum, match: /\A[A-Za-z0-9+\/]{21}[AQgw]==\z/
      validate content_type, size: 0..255
    end

    # Where the browser sends the file, with a `PUT` and these headers, and the id its form sends afterwards:
    # `user.avatar.attach(signed_id)`.
    struct DirectUploadResponse
      include Azu::Response::Negotiable
      include JSON::Serializable

      getter signed_id : String
      getter url : String
      getter headers : Hash(String, String)

      def initialize(@signed_id : String, @url : String, @headers : Hash(String, String))
      end

      def render_json : String
        to_json
      end
    end

    # Lets a browser send one file to the app's service. Who may is for the endpoint that calls it to decide, before:
    #
    # ```
    # struct DirectUploadEndpoint
    #   include Azu::Endpoint(Azu::Storage::DirectUploadRequest, Azu::Storage::DirectUploadResponse)
    #
    #   post "/direct_uploads"
    #   require_role :member
    #
    #   def call : Azu::Storage::DirectUploadResponse
    #     Azu::Storage.direct_upload!(direct_upload_request, max_size: 20 * 1024 * 1024, content_types: ["image/*"])
    #   end
    # end
    # ```
    #
    # Refuses a file over *max_size* bytes, or of a type that is not in *content_types* (`image/png`, `image/*`), with 422.
    # The type is what the browser says: the service holds it to the size and the checksum, and nobody looks inside.
    #
    # The row is written now, and the file comes within *expires_in* or never. A blob that is not attached goes with the
    # others nobody attached (`Blob.each_unattached`).
    def self.direct_upload!(request : DirectUploadRequest, max_size : Int, content_types : Enumerable(String)? = nil, metadata : JSON::Any? = nil, expires_in : Time::Span = 5.minutes) : DirectUploadResponse
      raise Response::ValidationError.new("byte_size", "must be at most #{max_size}") if request.byte_size > max_size
      blob = Blob.expect(request, metadata)
      raise Response::ValidationError.new("content_type", "is not allowed") unless content_types.nil? || content_types.any? { |allowed| Storage.type?(blob.content_type, allowed) }
      upload = blob.service.url_for_direct_upload(blob.key, expires_in, blob.content_type, blob.byte_size, blob.checksum)
      blob.save!
      DirectUploadResponse.new(blob.signed_id, upload.url, upload.headers)
    end

    # :nodoc:
    # Whether *type* is *pattern*, or one of the `image/*` it stands for.
    def self.type?(type : String, pattern : String) : Bool
      pattern = pattern.downcase
      pattern.ends_with?("/*") ? type.starts_with?(pattern.rchop('*')) : type == pattern
    end

    class Blob
      # :nodoc:
      SIGNED_ID = "storage-blob"

      # Names this blob in a form, so that nobody can attach one they were not given. Good for a day: `SweepJob` leaves an
      # unattached blob alone for two.
      def signed_id(expires_in : Time::Span? = 1.day) : String
        SignedToken.sign(SIGNED_ID, id!, expires_in, Storage.config.secret)
      end

      # The blob of a `signed_id`; nil for one that is wrong or expired, and for a blob that is gone.
      def self.find_signed?(signed_id : String) : Blob?
        find?(SignedToken.verify(SIGNED_ID, signed_id, Storage.config.secret).as_i64)
      rescue SignedToken::Invalid | TypeCastError
        nil
      end

      # As `find_signed?`, but raises `NotFound`.
      def self.find_signed!(signed_id : String) : Blob
        find_signed?(signed_id) || raise NotFound.new("This is not the id of a kept file, or it has expired")
      end

      # :nodoc:
      # The blob of a *signed_id* once its file has arrived.
      def self.arrived!(signed_id : String) : Blob
        find_signed!(signed_id).tap do |blob|
          raise NotFound.new("The file was not uploaded") unless blob.service.exist?(blob.key)
          blob.service.received(blob.key, blob.content_type)
        end
      end

      # :nodoc:
      # The row for a file that is still to come, not saved yet.
      def self.expect(request : DirectUploadRequest, metadata : JSON::Any?) : Blob
        filename = clean(request.filename)
        new(Storage.generate_key, filename, type_of(request.content_type, filename), Storage.service.name, request.byte_size, request.checksum,
          metadata || JSON::Any.new({} of String => JSON::Any), Clock.now)
      end
    end

    abstract class Attached
      # Attaches the file a browser has sent to the service itself, by the `signed_id` it was given for it. Raises
      # `NotFound` for an id that is wrong or expired, and for a file that never arrived.
      def attach(signed_id : String) : Attachment
        @owner.record_id
        attach(Blob.arrived!(signed_id))
      end
    end
  end
end
