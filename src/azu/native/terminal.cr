require "./pty"

module Azu
  module Native
    # A program in a terminal of its own, as in a terminal window: a shell, an editor, a build.
    #
    # ```
    # terminal = Azu::Native::Terminal.new(directory: Path.home, columns: 120, rows: 40)
    # terminal.write("ls\r")
    # terminal.each_output { |bytes| STDOUT.write(bytes) }
    # terminal.wait.exit_code
    # ```
    #
    # `TerminalChannel` connects one to a page. It runs in the desktop shell only: whoever reaches a terminal has the
    # person's files, and a web server must not offer that by mistake.
    class Terminal
      # What a terminal may measure, in cells.
      SIZE = 1..1000

      # How long a closed terminal's programs get to end before they are killed.
      PATIENCE = 1.second
      # A program that ended may leave output, and others that still write. The terminal closes once it is quiet this long.
      QUIET = 100.milliseconds

      getter pid : LibC::PidT

      @io : IO::FileDescriptor
      @status : ::Process::Status?
      @waiting_since : Time::Instant?
      @closed = false

      # Starts *command*, the person's shell by default. *env* is added to the environment the app was started with,
      # without what the app itself keeps there (`Native.person_environment`).
      #
      # Raises `Unsupported` outside the desktop shell, `Failed` when the command cannot be started.
      def initialize(command : String? = nil, arguments : Array(String)? = nil, *, directory : Path | String = Path.home,
                     env : Hash(String, String) = {} of String => String, columns : Int32 = 80, rows : Int32 = 24)
        raise Unsupported.new("A terminal needs the desktop shell: this program runs without one") unless Native.available?
        check_size(columns, rows)
        variables = Native.person_environment.merge({"TERM" => "xterm-256color", "COLORTERM" => "truecolor"}).merge!(env)
        command ||= variables["SHELL"]?.presence || "/bin/sh"
        arguments ||= command_line_shell? ? ["-l"] : [] of String
        program = ::Process.find_executable(command, variables["PATH"]?, directory) || raise Failed.new("#{command} was not found")

        @lock = Mutex.new
        @done = ::Channel(Nil).new
        @pid, @io = start(program, [command] + arguments, variables, directory.to_s, columns, rows)
        spawn(name: "azu-native-terminal") { finish }
      end

      # Calls the block with what the programs print, until they have ended. While the block runs nothing more is
      # read, and a program that prints faster than that waits: a slow reader costs no memory.
      def each_output(& : Bytes ->) : Nil
        buffer = Bytes.new(16 * 1024)
        while (size = read(buffer)) > 0
          yield buffer[0, size]
        end
      end

      # Types *input*. It waits while the program does not read.
      def write(input : String | Bytes) : Nil
        @io.write(input.is_a?(String) ? input.to_slice : input)
      rescue IO::Error
        # the program has ended
      end

      def resize(columns : Int32, rows : Int32) : Nil
        check_size(columns, rows)
        @lock.synchronize { Pty.resize(@io.fd, columns, rows) unless @closed }
      end

      # Waits until the command has ended. Something has to read its output meanwhile: a program that waits for its
      # reader does not end, and on macOS none ends before its last output was read. The status of one that was closed says by which signal.
      def wait : ::Process::Status
        @done.receive?
        @status || raise Error.new("The terminal's program ended without a status")
      end

      def ended? : Bool
        !@status.nil?
      end

      # Closes the terminal: its programs are told to hang up, and killed when they do not.
      def close : Nil
        hang_up
        @lock.synchronize do
          return if @closed
          @closed = true
          @io.close
        end
      rescue IO::Error
      end

      private def command_line_shell? : Bool
        # macOS starts apps with a bare PATH, which the person's profile completes
        {{ flag?(:darwin) }}
      end

      private def check_size(columns : Int32, rows : Int32) : Nil
        return if SIZE.includes?(columns) && SIZE.includes?(rows)
        raise ArgumentError.new("a terminal measures #{SIZE.begin} to #{SIZE.end} cells, not #{columns} x #{rows}")
      end

      private def start(program, argv, variables, directory, columns, rows) : {LibC::PidT, IO::FileDescriptor}
        master, tty = Pty.open(columns, rows)
        begin
          pid = Crystal::System::Process.azu_spawn_on_terminal(program, argv, variables, directory, tty)
          io = IO::FileDescriptor.new(master)
          io.sync = true
          {pid, io}
        rescue error : RuntimeError
          LibC.close(master)
          raise Failed.new(error.message || "The terminal could not be started")
        ensure
          LibC.close(tty)
        end
      end

      private def read(buffer : Bytes) : Int32
        @waiting_since = Time.instant
        @io.read(buffer)
      rescue IO::Error
        0 # Linux reports the end of a terminal as an error
      ensure
        @waiting_since = nil
      end

      private def finish : Nil
        @status = ::Process.new(Crystal::System::Process.new(@pid)).wait
        @done.close
        until @closed
          since = @waiting_since
          break if since && Time.instant - since > QUIET
          sleep QUIET / 2
        end
        close
      end

      # The shell's group, and that of the command it is running, which is another one. What a shell that has ended
      # left in the background stays, as in any terminal.
      private def hang_up : Nil
        groups = @lock.synchronize do
          return if @closed || ended?
          [@pid, Pty.foreground_group(@io.fd)].compact.uniq!
        end
        groups.each { |group| signal(group, Signal::HUP) }
        groups.each { |group| signal(group, Signal::CONT) } # a stopped program does not see the first
        spawn(name: "azu-native-terminal-end") do
          deadline = Time.instant + PATIENCE
          while groups.any? { |group| alive?(group) } && Time.instant < deadline
            sleep 20.milliseconds
          end
          groups.each { |group| signal(group, Signal::KILL) }
        end
      end

      private def alive?(group : LibC::PidT) : Bool
        LibC.kill(-group, 0) == 0
      end

      private def signal(group : LibC::PidT, signal : Signal) : Nil
        LibC.kill(-group, signal.value)
      end
    end
  end
end
