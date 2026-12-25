require "c/fcntl"
require "c/unistd"

# :nodoc:
lib LibC
  struct AzuWinsize
    rows : UInt16
    columns : UInt16
    width : UInt16
    height : UInt16
  end

  fun azu_posix_openpt = posix_openpt(flags : Int) : Int
  fun azu_grantpt = grantpt(fd : Int) : Int
  fun azu_unlockpt = unlockpt(fd : Int) : Int
  fun azu_ptsname = ptsname(fd : Int) : Char*
  fun azu_setsid = setsid : PidT
  fun azu_tcgetpgrp = tcgetpgrp(fd : Int) : PidT
  fun azu_ioctl = ioctl(fd : Int, request : ULong, ...) : Int
end

# :nodoc:
#
# `Process.new` cannot give a program a controlling terminal: that takes `setsid` and an ioctl between `fork` and
# `exec`. This is `Process.spawn` of the standard library with those two calls. It uses the library's own fork, which
# keeps signals and file descriptors from leaking; those internals are pinned by spec/azu/native/terminal_spec.cr.
struct Crystal::System::Process
  # Starts *argv* on the terminal *tty*. *program*, *directory* and *env* are ready for the child, which may not
  # allocate.
  def self.azu_spawn_on_terminal(program : String, argv : Array(String), env : Hash(String, String), directory : String, tty : LibC::Int) : LibC::PidT
    _, arguments = prepare_args(argv)
    variables = Env.make_envp(env, true)
    failed, tell = FileDescriptor.system_pipe
    pid = fork_for_exec || azu_exec_on_terminal(program, arguments, variables, directory, tty, tell)

    LibC.close(tell)
    errno = uninitialized LibC::Int
    size = LibC.read(failed, pointerof(errno).as(Void*), sizeof(LibC::Int))
    LibC.close(failed)
    return pid unless size == sizeof(LibC::Int)

    # the child ended by itself: take its status, or it stays in the handler's table
    SignalChildHandler.wait(pid).receive
    raise RuntimeError.from_os_error("Could not start #{program} in #{directory}", Errno.new(errno))
  end

  # In the child, between fork and exec: system calls only. *tell* closes by itself when `exec` succeeds.
  private def self.azu_exec_on_terminal(program, arguments, variables, directory, tty, tell) : NoReturn
    LibC.azu_setsid
    if LibC.azu_ioctl(tty, Azu::Native::Pty::TIOCSCTTY, 0) == 0 && azu_use_terminal(tty) && LibC.chdir(directory) == 0
      LibC.execve(program, arguments, variables)
    end
    errno = Errno.value.value
    LibC.write(tell, pointerof(errno).as(Void*), sizeof(LibC::Int))
    LibC._exit(127)
  end

  # `dup2` also clears close-on-exec, unless *tty* has the number already.
  private def self.azu_use_terminal(tty) : Bool
    LibC.dup2(tty, 0) == 0 && LibC.dup2(tty, 1) == 1 && LibC.dup2(tty, 2) == 2
  end
end

module Azu
  module Native
    # :nodoc:
    #
    # The two ends of a pseudo-terminal.
    module Pty
      {% if flag?(:darwin) %}
        TIOCSCTTY  = 0x20007461_u64
        TIOCSWINSZ = 0x80087467_u64
        TIOCGWINSZ = 0x40087468_u64
      {% else %}
        TIOCSCTTY  = 0x540E_u64
        TIOCSWINSZ = 0x5414_u64
        TIOCGWINSZ = 0x5413_u64
      {% end %}

      # The master and the program's side, both closed on exec. The caller closes them.
      def self.open(columns : Int32, rows : Int32) : {LibC::Int, LibC::Int}
        master = LibC.azu_posix_openpt(LibC::O_RDWR | O_NOCTTY)
        raise RuntimeError.from_errno("posix_openpt") if master < 0
        begin
          close_on_exec(master)
          raise RuntimeError.from_errno("unlockpt") if LibC.azu_grantpt(master) != 0 || LibC.azu_unlockpt(master) != 0
          name = LibC.azu_ptsname(master)
          raise RuntimeError.from_errno("ptsname") if name.null?
          tty = LibC.open(name, LibC::O_RDWR | O_NOCTTY | LibC::O_CLOEXEC)
          raise RuntimeError.from_errno("open the terminal") if tty < 0
          resize(tty, columns, rows)
          {master, tty}
        rescue error
          LibC.close(master)
          raise error
        end
      end

      def self.resize(fd : LibC::Int, columns : Int32, rows : Int32) : Nil
        size = LibC::AzuWinsize.new(rows: rows.to_u16, columns: columns.to_u16)
        raise RuntimeError.from_errno("resize the terminal") if LibC.azu_ioctl(fd, TIOCSWINSZ, pointerof(size)) != 0
      end

      # The process group that has the terminal now: the command a shell is running.
      def self.foreground_group(master : LibC::Int) : LibC::PidT?
        group = LibC.azu_tcgetpgrp(master)
        group if group > 0
      end

      private O_NOCTTY = {{ flag?(:darwin) ? 0x20000 : 0o400 }}

      private def self.close_on_exec(fd : LibC::Int) : Nil
        raise RuntimeError.from_errno("fcntl") if LibC.fcntl(fd, LibC::F_SETFD, LibC::FD_CLOEXEC) == -1
      end
    end
  end
end
