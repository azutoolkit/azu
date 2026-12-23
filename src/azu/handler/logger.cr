require "colorize"
require "http/server/handler"
require "../access_log"
require "../log_text"

module Azu
  module Handler
    class Logger
      include HTTP::Handler

      # Without an explicit log, the log of the app serving the request (`Azu.current_config`).
      def initialize(@log : ::Log? = nil)
      end

      def log : ::Log
        @log || Azu.current_config.log
      end

      def call(context : HTTP::Server::Context)
        start = Time.instant

        begin
          call_next(context)
        ensure
          write(context, Time.instant - start)
        end
      end

      # As `log.info`, but the entry of a request served on a thread of its own goes to `Log` through that thread's lane
      # (see `AccessLog`).
      private def write(context : HTTP::Server::Context, elapsed : Time::Span) : Nil
        log = self.log
        lane = ThreadedServer::Worker.current?.try(&.access_lines)
        return log.info { message(context, elapsed) } unless lane

        return unless log.level <= ::Log::Severity::Info && (backend = log.backend)
        lane.push(::Log::Emitter.new(log.source, ::Log::Severity::Info, nil).emit(message(context, elapsed)), backend)
      end

      # Written into one string, without one for each part: garbage is what threads wait for each other for.
      private def message(context : HTTP::Server::Context, elapsed : Time::Span) : String
        request = context.request
        target = LogText.target(request.resource)
        endpoint = context.azu_endpoint || "unknown"
        status = context.response.status_code

        String.build((Colorize.enabled? ? COLORED_SIZE : LINE_SIZE) + target.bytesize + endpoint.bytesize) do |line|
          paint(line, "32;4", "39;24") { address(line, request.remote_address) }
          line << " ⤑ "
          paint(line, "33") { line << LogText.safe(request.method, LogText::REASON_LENGTH) }
          line << " Path: "
          paint(line, "94") { line << target }
          line << " Endpoint: "
          paint(line, "35") { line << endpoint }
          line << " Status: "
          paint(line, status_color(status)) { line << status }
          line << " Latency: "
          paint(line, "32") { latency(line, elapsed) }
        end
      end

      # What the line needs besides the target and the endpoint; one that needs more grows.
      private LINE_SIZE    =  96
      private COLORED_SIZE = 160

      # The codes are written here because `Colorize` keeps the last color in a variable of the whole process: the lines
      # of two threads would get each other's.
      private def paint(io : IO, color : String, reset : String = "39", & : ->) : Nil
        return yield unless Colorize.enabled?
        io << "\e[" << color << 'm'
        yield
        io << "\e[" << reset << 'm'
      end

      private def address(io : IO, address : Socket::Address?) : Nil
        case address
        when nil               then io << '-'
        when Socket::IPAddress then io << address.address
        else                        io << address
        end
      end

      private def latency(io : IO, elapsed : Time::Span) : Nil
        millis = elapsed.total_milliseconds
        if millis >= 1
          io << millis.round(2) << "ms"
        else
          io << (millis * 1000).round(2) << "µs"
        end
      end

      private def status_color(status : Int32) : String
        case status
        when 200..299 then "32"
        when 300..399 then "34"
        when 400..499 then "33"
        when 500..599 then "31"
        else               "97"
        end
      end
    end
  end
end
