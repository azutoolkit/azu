require "http/server"

class HTTP::Server::Response
  # :nodoc:
  #
  # Ends a response whose headers are out without completing it: what was written is sent, the last chunk of a chunked
  # body is not. A client takes a body that ends with its last chunk for a whole one, however little of it there is.
  # HTTP/2 and HTTP/3 responses reset their stream instead.
  def abort : Nil
    @original_output.abort
  end

  class Output
    # :nodoc:
    def abort : Nil
      flush unless closed?
    rescue HTTP::Server::ClientError
      # The client is gone already
    ensure
      @closed = true
    end
  end
end
