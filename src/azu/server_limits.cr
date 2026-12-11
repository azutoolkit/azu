require "socket"
require "openssl"

module Azu
  # Counts the connections a server serves, so that one over the limit is turned away.
  class ConnectionGate
    getter max : Int32

    def initialize(@max : Int32)
      @open = Atomic(Int32).new(0)
    end

    # Takes a place; false when all are taken. With no limit it always succeeds.
    def admit? : Bool
      return true if @max <= 0
      loop do
        current = @open.get
        return false if current >= @max
        return true if @open.compare_and_set(current, current + 1)[1]
      end
    end

    def leave : Nil
      @open.sub(1) if @max > 0
    end

    def open : Int32
      @open.get
    end
  end

  # Where the requests of a connection begin and end in the bytes the client sends, read the way `HTTP::Request.from_io`
  # reads them: the end of each request's headers, and the end of its body when it has a `Content-Length` (or none,
  # which is a body of 0) or is `Transfer-Encoding: chunked` (its chunks read as `HTTP::ChunkedContent` reads them). A
  # header name is matched as `HTTP::Headers` matches it (case-insensitively, `_` as `-`).
  #
  # Where the stream cannot tell where the body ends exactly as the server's parser will, it does not guess: another
  # `Transfer-Encoding`, one along with a `Content-Length`, a `Content-Length` it cannot read whole (a duplicate, a value
  # that is not plain digits, a line longer than `LINE_LIMIT`), a header line the parser refuses (no name, a name that is
  # not a token, which covers a folded line, a stray CR), or a chunk it does not read as plainly (a size of more than
  # `MAX_CHUNK_DIGITS` hex digits or with spaces, a line end that is not CRLF or LF, a size line longer than
  # `LINE_LIMIT`, trailers) makes the body, or what is left of it, one of unknown length, which ends where the server
  # answers it: `restart` scans for the next request.
  class RequestStream
    # The bytes of a header line kept to read it. A framing header (`Content-Length`, `Transfer-Encoding`) is read only
    # when its whole line fits; the name of any other line is told apart from those within it.
    LINE_LIMIT = 64
    # The most digits of a `Content-Length` read: more could overflow `Int64`, so the length is unknown.
    MAX_DIGITS = 18
    # The most hex digits of a chunk size read: `HTTP::ChunkedContent` reads the size as an `Int32`.
    MAX_CHUNK_DIGITS = 7

    CONTENT_LENGTH    = "content-length".to_slice
    TRANSFER_ENCODING = "transfer-encoding".to_slice
    TOKEN_SYMBOLS     = "!#$%&'*+-.^_`|~".to_slice
    CHUNKED           = "chunked".to_slice

    # Where a chunked body is: in a chunk-size line, in a chunk's data (`@body_left` bytes of it), at the line end after
    # the data, or at the line end after the last chunk's size line (the blank line that ends a body with no trailers).
    enum Chunk
      None
      Size
      Data
      DataEnd
      LastEnd
    end

    # The requests whose headers have ended.
    getter parsed : Int32 = 0
    # Bytes of the next request's headers have arrived (its blank lines included).
    getter? partial : Bool = false
    # The body length the headers of the last request gave; nil when it is unknown.
    getter body_length : Int64? = 0_i64

    @body_left : Int64? = 0_i64

    def initialize
      @line = Bytes.new(LINE_LIMIT)
      @line_length = 0
      @carriage_returns = 0
      @last_byte = 0_u8
      @seen_line = false
      @in_body = false
      @content_length = nil.as(Int64?)
      @unknown_length = false
      @chunked = false
      @chunk = Chunk::None
      @chunk_size = 0
      @chunk_digits = 0
      @chunk_line = 0
      @extension = false
      @cr = false
    end

    # In the body of the last request whose headers ended, its length known or not.
    def in_body? : Bool
      @in_body
    end

    # In the body of a request whose length the headers did not give.
    def unknown_body? : Bool
      @in_body && @body_left.nil?
    end

    def feed(bytes : Bytes) : Nil
      index = 0
      while index < bytes.size
        if !@in_body
          index = scan(bytes, index)
        elsif @chunk.none? || @chunk.data?
          left = @body_left || return
          taken = Math.min(left, (bytes.size - index).to_i64)
          index += taken
          @body_left = left - taken
          end_data if left == taken
        else
          frame(bytes[index])
          index += 1
        end
      end
    end

    # The answer to a body of unknown length was written: what comes next is a new request.
    def restart : Nil
      @in_body = false
      @chunk = Chunk::None
      start_headers
    end

    # Scans header bytes from *index*; returns the index just past the blank line that ends them, or the end of *bytes*.
    # A line ends in LF, and a CR just before it is not part of it; blank lines before the request line are not the end.
    private def scan(bytes : Bytes, index : Int32) : Int32
      @partial = true
      while index < bytes.size
        byte = bytes[index]
        index += 1
        if byte == '\n'.ord
          return index if end_line
        else
          @line[@line_length] = byte if @line_length < LINE_LIMIT
          @line_length += 1
          @carriage_returns += 1 if byte == '\r'.ord
          @last_byte = byte
        end
      end
      index
    end

    # The first line is the request line, the next ones are headers; true at the blank line that ends them.
    private def end_line : Bool
      length, stray_cr = @line_length, @carriage_returns
      if length > 0 && @last_byte == '\r'.ord
        length -= 1
        stray_cr -= 1
      end
      @line_length = @carriage_returns = 0
      if length == 0
        return false unless @seen_line
        end_headers
        return true
      end
      if @seen_line
        read_header(length, stray_cr > 0)
      else
        @seen_line = true
      end
      false
    end

    private def read_header(length : Int32, stray_cr : Bool) : Nil
      window = @line[0, Math.min(length, LINE_LIMIT)]
      colon = window.index(':'.ord.to_u8)
      # No colon within the window: a name of LINE_LIMIT bytes or more is not a framing header (the server refuses a
      # line with no colon at all).
      return unknown_length! if stray_cr || (colon.nil? && length <= LINE_LIMIT)
      return unless colon
      name = window[0, colon]
      return unknown_length! unless token?(name)
      value = window[colon + 1..] if length <= LINE_LIMIT
      if header?(name, TRANSFER_ENCODING)
        read_transfer_encoding(value)
      elsif header?(name, CONTENT_LENGTH)
        read_length(value)
      end
    end

    # Only one `Transfer-Encoding`, `chunked` exactly: the parser compares the value (all of the header's values, joined)
    # with `"chunked"` and answers any other `501`.
    private def read_transfer_encoding(value : Bytes?) : Nil
      chunked = !@chunked && value.try { |bytes| bytes[blank_prefix(bytes)..] == CHUNKED }
      chunked ? (@chunked = true) : unknown_length!
    end

    # *value*: what follows the colon, nil when the line did not fit. Only one `Content-Length`, of plain digits.
    private def read_length(value : Bytes?) : Nil
      length = value.try { |bytes| digits(bytes) } unless @content_length
      length ? (@content_length = length) : unknown_length!
    end

    # `[ \t]*[0-9]{1,18}`, all of *bytes*; nil otherwise.
    private def digits(bytes : Bytes) : Int64?
      start = blank_prefix(bytes)
      count = bytes.size - start
      return unless 0 < count && count <= MAX_DIGITS
      bytes[start, count].reduce(0_i64) do |total, byte|
        return unless byte.unsafe_chr.ascii_number?
        total * 10 + (byte - '0'.ord.to_u8)
      end
    end

    # The spaces and tabs *bytes* starts with.
    private def blank_prefix(bytes : Bytes) : Int32
      bytes.index { |byte| byte != ' '.ord && byte != '\t'.ord } || bytes.size
    end

    # *name* is *expected* as `HTTP::Headers` compares names: ASCII letters in any case, `_` the same as `-`.
    private def header?(name : Bytes, expected : Bytes) : Bool
      return false unless name.size == expected.size
      name.each_with_index do |byte, index|
        byte += 32 if byte.unsafe_chr.ascii_uppercase?
        byte = '-'.ord.to_u8 if byte == '_'.ord
        return false unless byte == expected[index]
      end
      true
    end

    # An RFC 9110 token, as `HTTP.valid_token?` reads it.
    private def token?(name : Bytes) : Bool
      !name.empty? && name.all? { |byte| byte.unsafe_chr.ascii_alphanumeric? || TOKEN_SYMBOLS.includes?(byte) }
    end

    private def unknown_length! : Nil
      @unknown_length = true
    end

    private def end_headers : Nil
      @parsed += 1
      chunked = @chunked && !@unknown_length && !@content_length
      @body_length = @unknown_length || @chunked ? nil : (@content_length || 0_i64)
      @body_left = chunked ? 0_i64 : @body_length
      @chunk = chunked ? Chunk::Size : Chunk::None
      @in_body = chunked || @body_left != 0
      start_chunk_line
      start_headers
    end

    # The last byte of a body with a length, or of a chunk's data.
    private def end_data : Nil
      @chunk.data? ? (@chunk = Chunk::DataEnd) : (@in_body = false)
    end

    # A byte of a chunked body outside the data: of a chunk-size line, or of the CRLF (or LF) after a chunk's data
    # or after the last chunk's size line, which ends the body.
    private def frame(byte : UInt8) : Nil
      if @chunk.size?
        size_line(byte)
      elsif byte == '\r'.ord && !@cr
        @cr = true
      elsif byte == '\n'.ord
        @in_body = false if @chunk.last_end?
        @chunk = @chunk.last_end? ? Chunk::None : Chunk::Size
        @cr = false
      else
        unknown_chunk!
      end
    end

    # `[0-9A-Fa-f]{1,7}`, then an extension (`;` and anything), then an optional CR, then LF.
    private def size_line(byte : UInt8) : Nil
      @chunk_line += 1
      return unknown_chunk! if @chunk_line > LINE_LIMIT
      return end_size_line if byte == '\n'.ord
      return if @extension
      return unknown_chunk! if @cr # a CR only just before the LF
      digit = byte.unsafe_chr.to_i?(16)
      if digit && @chunk_digits < MAX_CHUNK_DIGITS
        @chunk_size = @chunk_size * 16 + digit
        @chunk_digits += 1
      elsif byte == ';'.ord && @chunk_digits > 0
        @extension = true
      elsif byte == '\r'.ord
        @cr = true
      else
        unknown_chunk!
      end
    end

    private def end_size_line : Nil
      return unknown_chunk! if @chunk_digits == 0
      @chunk = @chunk_size == 0 ? Chunk::LastEnd : Chunk::Data
      @body_left = @chunk_size.to_i64
      start_chunk_line
    end

    private def start_chunk_line : Nil
      @chunk_size = @chunk_digits = @chunk_line = 0
      @extension = @cr = false
    end

    # The rest of the body is of unknown length.
    private def unknown_chunk! : Nil
      @chunk = Chunk::None
      @body_left = nil
    end

    private def start_headers : Nil
      @partial = false
      @line_length = 0
      @carriage_returns = 0
      @seen_line = false
      @content_length = nil
      @unknown_length = false
      @chunked = false
    end
  end

  # The time rules of `ServerLimitsConfiguration` for one connection, as a state machine over what the client sends and
  # what the server writes. It reads the request, so it works on plain text: the socket itself for HTTP, the decrypted
  # stream for HTTPS.
  #
  # `Headers`: from the first byte of a request, or from the accept (a TLS handshake included), until the blank line
  # that ends the headers, under one deadline (`header_timeout`), however the client slices its writes. `Body`: until the
  # handler is done with it, each read within `read_timeout`, and the time the server waits for the body paid for at
  # `min_body_rate` (a credit of at most `read_timeout`, so a body that keeps that pace is never cut, however long it
  # is, and time the server spends not reading is not the client's). `Idle`: the connection waits for the next request,
  # `keep_alive_timeout`. The server never says when a request is over; it reads the socket only once it has used every
  # byte read before, so at a read after a final response (an informational `1xx`, `100 Continue`, is not one) every
  # request whose headers came is answered but one whose body is still read, however many were answered from the
  # buffer. Where the next request begins is known from the bytes (`RequestStream`), so a request the client sent along
  # with the previous one is timed from the end of that one's response, as headers or, once they are complete, as a body.
  # `Released`: an upgraded connection (WebSocket) has no limit at all.
  class RequestClock
    enum Phase
      Headers
      Body
      Idle
      Released
    end

    getter phase : Phase = Phase::Headers

    @deadline : Time::Instant?
    @waiting_since : Time::Instant?

    def initialize(@limits : ServerLimitsConfiguration)
      @deadline = @limits.header_timeout.try { |span| Time.instant + span }
      @stream = RequestStream.new
      @answered = 0
      @wrote = false
      @credit = Time::Span.zero
    end

    # How long the next read may wait, nil for as long as it takes; raises `ServerLimits::ClientTooSlow` when a deadline
    # has passed.
    def before_read : Time::Span?
      catch_up if @wrote || @phase.body?
      case @phase
      when .headers? then soonest(@deadline.try { |deadline| ServerLimits.remaining(deadline) }, @limits.read_timeout)
      when .body?
        @waiting_since = Time.instant
        soonest(@limits.read_timeout, body_credit)
      when .idle? then @limits.keep_alive_timeout
      end
    end

    def after_read(bytes : Bytes) : Nil
      return if @phase.released?
      pay_for_wait(bytes.size)
      return if bytes.empty?
      @stream.feed(bytes)
      if @stream.parsed > @answered
        start_body unless @phase.body?
      elsif @phase.idle? && @stream.partial?
        start_headers
      end
    end

    # A response, final or not, was written. Only a final one ends the request.
    def after_write(slice : Bytes) : Nil
      @wrote = true unless informational?(slice)
    end

    def release : Nil
      @phase = Phase::Released
    end

    # The bytes of a request's headers have come and the headers are late: the client can be told `408` before the
    # connection is closed, as no handler is answering it.
    def refusable? : Bool
      @phase.headers? && @stream.partial?
    end

    # The server reads the socket only once it has taken every byte read before (its buffer is empty), so every
    # request whose headers came has been answered, but the last one when the server is still reading its body. That
    # holds however many responses were written since the last read: requests the client sent together are answered
    # from the buffer, with no read between them. A body of unknown length ends where the server answers it, which is
    # the last request's answer when no earlier one was still owed. A response written while the body of its own request
    # is still read (a full-duplex handler) does not start that body's clock again.
    private def catch_up : Nil
      wrote, @wrote = @wrote, false
      answered = @stream.parsed
      if @stream.unknown_body?
        return unless wrote # the handler is reading it
        answered - @answered > 1 ? (answered -= 1) : @stream.restart
      elsif @stream.in_body?
        answered -= 1
      end
      return unless answered > @answered
      @answered = answered
      if @stream.parsed > @answered
        start_body
      elsif @stream.partial?
        start_headers
      else
        @phase = Phase::Idle
      end
    end

    private def start_headers : Nil
      @phase = Phase::Headers
      @deadline = @limits.header_timeout.try { |span| Time.instant + span }
    end

    private def start_body : Nil
      @phase = Phase::Body
      @credit = @limits.read_timeout || Time::Span.zero
      @waiting_since = nil
    end

    # The time the server waited for these bytes comes off the credit, and the bytes earn time at `min_body_rate`.
    private def pay_for_wait(size : Int32) : Nil
      since = @waiting_since || return
      @waiting_since = nil
      return unless @phase.body? && @limits.min_body_rate > 0
      cap = @limits.read_timeout || return
      earned = (size / @limits.min_body_rate).seconds
      @credit = {@credit - (Time.instant - since) + earned, cap}.min
    end

    private def body_credit : Time::Span?
      return if @limits.min_body_rate <= 0 || @limits.read_timeout.nil?
      raise ServerLimits::ClientTooSlow.new if @credit <= Time::Span.zero
      @credit
    end

    # `HTTP/1.x 1xx ...`: the status line of an informational response.
    private def informational?(slice : Bytes) : Bool
      slice.size > 9 && slice[0, 7] == "HTTP/1.".to_slice && slice[8] == ' '.ord && slice[9] == '1'.ord
    end

    private def soonest(first : Time::Span?, second : Time::Span?) : Time::Span?
      return second unless first
      return first unless second
      Math.min(first, second)
    end
  end

  # An accepted TCP connection with the limits of `ServerLimitsConfiguration`. A plain one runs its `RequestClock` on
  # the bytes it reads; under TLS it is the transport of a `LimitedSSLSocket`, which runs the clock on the decrypted
  # stream: this socket bounds the handshake, and holds every read of one decrypted read to the deadline the clock gave
  # it (`read_deadline`), however the client slices the TLS record; the bytes of a body record move that deadline as
  # they come, at `min_body_rate` (`earn`).
  class LimitedSocket < TCPSocket
    getter clock : RequestClock
    # Under TLS, when the read the layer above waits on has to end, however many reads of this socket it takes (a TLS
    # record can come a byte at a time).
    property read_deadline : Time::Instant?

    def initialize(@limits : ServerLimitsConfiguration, @gate : ConnectionGate?, @tls : Bool, *, handle, family, type, protocol, blocking)
      super(handle: handle, family: family, type: type, protocol: protocol, blocking: blocking)
      @clock = RequestClock.new(@limits)
      @admitted = Atomic(Int32).new(0)
      @tls_ready = false
      self.write_timeout = @limits.write_timeout
    end

    # Marks this socket as holding a place of the gate, given back when it is closed.
    def admitted! : Nil
      @admitted.set(1)
    end

    # The TLS handshake is done: the layer above sets the read timeouts from now on.
    def tls_ready! : Nil
      @tls_ready = true
    end

    # Takes every limit off (a WebSocket is meant to idle).
    def release(write_timeout : Time::Span? = nil) : Nil
      @clock.release
      self.read_timeout = nil
      self.write_timeout = write_timeout
    end

    # Answers a connection the server has no room for, and closes it. On a TLS port there is no way to say 503 in
    # plain text that a client could read, so the connection is just closed.
    def turn_away : Nil
      unless @tls
        self.write_timeout = 1.second
        self << "HTTP/1.1 503 Service Unavailable\r\nRetry-After: 1\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        flush
      end
    rescue IO::Error | Socket::Error
    ensure
      close rescue nil
    end

    private def unbuffered_read(slice : Bytes) : Int32
      # released: whoever took the connection over (a WebSocket, an HTTP/2 server) sets its own read timeout
      return super if @clock.phase.released?

      if @tls && @tls_ready # the layer above set when this read must end
        @read_deadline.try { |deadline| self.read_timeout = ServerLimits.remaining(deadline) }
        count = super
        earn(count)
        return count
      end

      self.read_timeout = @clock.before_read
      count = super
      @clock.after_read(slice[0, count]) unless @tls
      count
    rescue ex : IO::TimeoutError
      refuse_slow_request if !@tls && @clock.refusable?
      raise ServerLimits.client_too_slow(ex)
    end

    # Under TLS, the bytes of a body record earn time as they come, as decrypted ones do (`min_body_rate`, at most
    # `read_timeout` ahead), so a record need not arrive whole within `read_timeout`, and one dripped slower than the
    # rate is still cut. Without the rate each read of a body gets `read_timeout`, as over plain HTTP.
    private def earn(count : Int32) : Nil
      return unless count > 0 && @clock.phase.body?
      deadline = @read_deadline || return
      cap = @limits.read_timeout || return
      rate = @limits.min_body_rate
      earned = rate > 0 ? deadline + (count / rate).seconds : deadline + cap
      @read_deadline = {earned, Time.instant + cap}.min
    end

    private def unbuffered_write(slice : Bytes) : Nil
      @clock.after_write(slice) unless @tls
      super
    rescue ex : IO::TimeoutError
      raise ServerLimits.client_too_slow(ex)
    end

    private def unbuffered_close : Nil
      super
    ensure
      @gate.try(&.leave) if @admitted.swap(0) == 1
    end

    private def refuse_slow_request : Nil
      self.write_timeout = 1.second
      unbuffered_write("HTTP/1.1 408 Request Timeout\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".to_slice)
    rescue IO::Error | Socket::Error
    end
  end

  # The TLS side of a `LimitedSocket`: the same rules, run on the decrypted request.
  class LimitedSSLSocket < OpenSSL::SSL::Socket::Server
    def initialize(@transport : LimitedSocket, context : OpenSSL::SSL::Context::Server, sync_close : Bool, accept : Bool)
      @clock = @transport.clock
      super(@transport, context, sync_close, accept)
    end

    def accept : Nil
      super
      @transport.tls_ready!
    end

    # Shuts the TCP connection underneath down. See `ServerLimits.abort`.
    def abort_transport : Nil
      ServerLimits.shut(@transport)
    end

    def release(write_timeout : Time::Span? = nil) : Nil
      @transport.release(write_timeout)
    end

    def unbuffered_read(slice : Bytes) : Int32
      # released: the transport keeps the read timeout it is given (see `LimitedSocket#unbuffered_read`)
      return super if @clock.phase.released?

      timeout = @transport.read_timeout = @clock.before_read
      @transport.read_deadline = timeout.try { |span| Time.instant + span }
      count = super
      @clock.after_read(slice[0, count])
      count
    ensure
      @transport.read_deadline = nil
    end

    def unbuffered_write(slice : Bytes) : Nil
      @clock.after_write(slice)
      super
    end
  end

  # An `OpenSSL::SSL::Server` whose sockets are `LimitedSSLSocket`s.
  class LimitedSSLServer < OpenSSL::SSL::Server
    private def new_ssl_socket(io)
      LimitedSSLSocket.new(io.as(LimitedSocket), @context, @sync_close, @start_immediately)
    end
  end

  # A `TCPServer` whose connections are `LimitedSocket`s, counted against `max_connections`.
  class LimitedTCPServer < TCPServer
    getter gate : ConnectionGate

    ACCEPT_BACKOFF = 20.milliseconds
    @@accept_errors = LogBudget.new(1)

    # *tls*: the connections carry TLS, whose request is not what is read from the socket.
    def initialize(host : String, port : Int32, @limits : ServerLimitsConfiguration, reuse_port : Bool = false, @nodelay : Bool = false, @tls : Bool = false)
      @gate = ConnectionGate.new(@limits.max_connections)
      super(host, port, reuse_port: reuse_port)
    end

    def accept? : TCPSocket?
      loop do
        return if closed?
        pair = accept_pair || next
        socket = LimitedSocket.new(@limits, @gate, @tls, handle: pair[0], family: family, type: type, protocol: protocol, blocking: pair[1])
        socket.sync = sync?
        TCPNoDelay.apply(socket, @nodelay)
        if @gate.admit?
          socket.admitted!
          return socket
        end
        socket.turn_away
      end
    end

    # The next connection waiting. Out of file descriptors (`EMFILE`, `ENFILE`) is not a reason to spin: wait a moment,
    # say so once a second, and try again when a descriptor has been freed.
    private def accept_pair
      @fd_lock.read { system_accept }
    rescue ex : IO::Error
      raise ex unless ex.os_error.in?(Errno::EMFILE, Errno::ENFILE)
      write, _ = @@accept_errors.take
      ServerLimitsConfiguration::LOG.error { "Cannot accept connections: out of file descriptors; lower SERVER_MAX_CONNECTIONS or raise ulimit -n" } if write
      sleep ACCEPT_BACKOFF
      nil
    end
  end

  module ServerLimits
    # The client did not send the request, or take the response, in time (see `ServerLimitsConfiguration`): what the
    # reads and writes of a limited connection raise, and what `Handler::Rescuer` answers `408`. Any other
    # `IO::TimeoutError` (an upstream HTTP client, Redis, a database) is the server's own failure.
    class ClientTooSlow < IO::TimeoutError
      def initialize(message : String = "The client was too slow", cause : Exception? = nil)
        super(message, cause)
      end
    end

    # *ex* as a `ClientTooSlow`: a timeout of a limited connection's own read or write is the client's.
    def self.client_too_slow(ex : IO::TimeoutError) : ClientTooSlow
      ex.as?(ClientTooSlow) || ClientTooSlow.new(ex.message || "The client was too slow", ex)
    end

    # What is left until *deadline*; a deadline that has passed is a timeout now.
    def self.remaining(deadline : Time::Instant) : Time::Span
      left = deadline - Time.instant
      raise ClientTooSlow.new if left <= Time::Span.zero
      left
    end

    # Takes the limits off *io* once a handler has upgraded the connection. *write_timeout* stays on it (nil for
    # none): how long one write may wait for a peer that stopped reading.
    def self.release(io : IO, write_timeout : Time::Span? = nil) : Nil
      case io
      when LimitedSocket    then io.release(write_timeout)
      when LimitedSSLSocket then io.release(write_timeout)
      when Socket           then io.write_timeout = write_timeout
      end
    end

    # Ends *io* now, whatever a fiber is doing with it. `IO#close` flushes first and waits for a write that is in
    # progress, so a writer stuck on a peer that stopped reading keeps the connection for as long as its write
    # timeout (for good without one). Shutting the socket down first fails that write, and the close goes through.
    def self.abort(io : IO) : Nil
      case io
      when LimitedSSLSocket then io.abort_transport
      when Socket           then shut(io)
      end
      io.close
    rescue IO::Error | OpenSSL::Error
      # already closed, or the TLS goodbye could not be written: the connection is gone either way
    end

    # :nodoc:
    def self.shut(socket : Socket) : Nil
      socket.close_write
      socket.close_read
    rescue IO::Error | Socket::Error
    end

    # Binds *server* to a plain TCP listener whose connections are limited; returns its address.
    def self.bind_tcp(server : HTTP::Server, limits : ServerLimitsConfiguration, host : String, port : Int32, reuse_port : Bool, nodelay : Bool = false) : Socket::IPAddress
      tcp_server = LimitedTCPServer.new(host, port, limits, reuse_port, nodelay)
      begin
        server.bind(tcp_server)
      rescue ex
        tcp_server.close
        raise ex
      end
      tcp_server.local_address
    end
  end
end
