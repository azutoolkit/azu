module Azu
  module Storage
    # :nodoc:
    # What the modules that are loaded need a program for. Of several *programs*, one is enough.
    record Tool, purpose : String, package : String, programs : Array(String) do
      def program : String?
        programs.find { |name| Process.find_executable(name) }
      end
    end

    # :nodoc:
    TOOLS = [] of Tool

    Instrumentation.storage_tools = -> do
      TOOLS.map { |tool| Instrumentation::StorageTool.new(tool.purpose, tool.program, tool.package) }
    end

    # Runs the programs that read files from strangers: arguments go to the program as they are, without a shell, and it
    # sees none of the app's environment. One that takes too long is killed. `config.storage.command` is the one in use.
    class Command
      # The program is not installed.
      class Missing < Error
      end

      # The program answered with an error, or was killed.
      class Failed < Error
      end

      # It was killed: it ran longer than `timeout`.
      class TimedOut < Failed
      end

      # As many programs run as may, and none ended in time.
      class Busy < Error
      end

      # What is kept of a program's output; the rest is read and dropped.
      MAX_OUTPUT = 64 * 1024

      # How long a program may run.
      property timeout : Time::Span = 30.seconds
      # How long to wait for a slot.
      property patience : Time::Span = 5.seconds
      getter limit : Int32

      # *limit*: how many programs run at the same time.
      def initialize(@limit : Int32 = 2)
        raise ArgumentError.new("limit must be at least 1") if limit < 1
        @slots = ::Channel(Nil).new(limit)
      end

      # Yields once fewer than `limit` others are in here. Raises `Busy` after `patience`. Not to be nested.
      def slot(& : -> T) : T forall T
        select
        when @slots.send(nil)
        when timeout(patience)
          raise Busy.new("Too many files are being processed")
        end
        begin
          yield
        ensure
          @slots.receive
        end
      end

      # Runs *program* in *directory* and answers what it printed. Call it in a `slot`.
      def run(program : String, arguments : Array(String), directory : String, environment : Hash(String, String) = {} of String => String) : String
        process = start(program, arguments, directory, environment)
        output, error = drain(process.output), drain(process.error)
        ended = ::Channel(Process::Status).new(1)
        spawn(name: "azu-storage-command") { ended.send(process.wait) }

        select
        when status = ended.receive
          said = {output.receive, error.receive}
          return said[0] if status.success?
          Log.debug { "#{File.basename(program)}: #{said[1].lines.first?}" }
          raise Failed.new("#{File.basename(program)} could not process the file")
        when timeout(timeout)
          process.terminate(graceful: false) rescue nil
          # It writes into the directory until it is gone
          ended.receive
          # What the program started may still hold the other ends
          process.output.close
          process.error.close
          raise TimedOut.new("#{File.basename(program)} took more than #{timeout.total_seconds} seconds")
        end
      end

      private def start(program : String, arguments : Array(String), directory : String, environment : Hash(String, String)) : Process
        env = {"PATH" => ENV["PATH"]?, "HOME" => directory, "TMPDIR" => directory, "LC_ALL" => "C"} of String => String?
        Process.new(program, arguments, env: env.merge(environment), clear_env: true, chdir: directory,
          output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
      rescue File::NotFoundError | File::AccessDeniedError
        raise Missing.new("#{File.basename(program)} cannot be run: is it installed?")
      end

      private def drain(pipe : IO) : ::Channel(String)
        read = ::Channel(String).new(1)
        spawn(name: "azu-storage-command") do
          kept = IO::Memory.new
          buffer = Bytes.new(8192)
          begin
            while (count = pipe.read(buffer)) > 0
              kept.write(buffer[0, Math.min(count, MAX_OUTPUT - kept.bytesize)])
            end
          rescue IO::Error # closed at the timeout
          end
          read.send(kept.to_s.scrub)
        end
        read
      end
    end

    class Configuration
      # Runs the external programs of storage, for all apps with this configuration.
      property command : Command = Command.new
    end
  end
end
