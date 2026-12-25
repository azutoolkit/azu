# Runs an Azu app as a native desktop app, on macOS and Linux.
#
# Opt in with `require "azu/native"` after `require "azu"`. A desktop shell (the Rust crate in `native/shell` of this
# repository) opens the window, starts the app and passes the window's requests to it over a private Unix socket: no
# network port is opened. The app keeps its router, handlers, sessions, channels and pages.
#
# Without the shell (`AZU_NATIVE_SOCKET` is not set) this changes nothing: the same program is a web server.
#
# `Azu::Native.boot` (`require "azu/native/boot"`) prepares the data folder, secrets and database of an installed app.
require "../../azu"
require "./boot"
require "./bridge"
require "./configuration"
require "./dialog"
require "./menu"
require "./window"
require "./shortcut"
require "./keychain"
require "./updater"
require "./terminal_channel"

module Azu
  module Native
    LOG = ::Log.for("Azu::Native")

    # A socket's path must fit in 104 bytes on macOS, with the zero at its end.
    MAX_SOCKET_PATH = 103

    @@bridge : Bridge?
    @@listeners = Hash(String, Array(Bridge::Listener)).new
    @@on_ready = [] of ->
    @@lock = Mutex.new

    # Asks the desktop shell to do something. The features of `Azu::Native` are built on it; an app needs it only for
    # calls it added to its own shell. Without *timeout* it takes `config.native.call_timeout`; nil waits.
    #
    # Raises `Unsupported` without a shell, or when the shell does not know the call.
    def self.call(name : String, arguments = NamedTuple.new, timeout : Time::Span? = Azu.current_config.native.call_timeout) : JSON::Any
      bridge = @@lock.synchronize { @@bridge } || raise Unsupported.new("#{name} needs the desktop shell: this program runs without one")
      bridge.call(name, arguments, timeout)
    end

    # Whether native calls can be made: the app runs in the desktop shell, or in a spec's `Native.fake`.
    def self.available? : Bool
      running? || @@lock.synchronize { !@@bridge.nil? }
    end

    # Calls the block once the shell is there, just before the app is ready. An initializer runs earlier than that:
    # set the menu, the tray and the shortcuts here. Without the shell the block is never called.
    #
    # ```
    # Azu::Native.on_ready do
    #   Azu::Native.shortcut("CmdOrCtrl+Shift+N") { Azu::Native::Window.show }
    # end
    # ```
    def self.on_ready(&block : ->) : Nil
      @@lock.synchronize { @@on_ready << block }
    end

    # Calls the block for each *event* of the shell, in a fiber of its own.
    def self.on(event : String, &block : JSON::Any ->) : Nil
      @@lock.synchronize { (@@listeners[event] ||= [] of Bridge::Listener) << block }
    end

    # :nodoc:
    def self.connect(io : IO, on_close : -> = -> { }) : Bridge
      bridge = Bridge.new(io, ->dispatch(String, JSON::Any), on_close)
      @@lock.synchronize { @@bridge = bridge }
      bridge
    end

    # :nodoc:
    #
    # In fibers of their own: the app starts without waiting for them, and a failing one is a line in the log.
    def self.ready : Nil
      @@lock.synchronize { @@on_ready.dup }.each do |block|
        spawn(name: "azu-native-ready") do
          block.call
        rescue error
          LOG.error(exception: error) { "A block of Azu::Native.on_ready failed" }
        end
      end
    end

    # :nodoc:
    def self.disconnect : Nil
      @@lock.synchronize { @@bridge.tap { @@bridge = nil } }.try(&.close)
    end

    private def self.dispatch(event : String, data : JSON::Any) : Nil
      listeners = @@lock.synchronize { @@listeners[event]?.try(&.dup) }
      listeners.try &.each do |listener|
        listener.call(data)
      rescue error
        LOG.error(exception: error) { "A listener for the native event #{event} failed" }
      end
    end

    # Only this user may reach the app's socket: whoever can connect to it is the window, with the person's session.
    protected def self.check_socket(path : String) : Nil
      if path.bytesize > MAX_SOCKET_PATH
        raise Azu::Configuration::BootError.new("#{SOCKET_VARIABLE} is #{path.bytesize} bytes long; a socket's path may have #{MAX_SOCKET_PATH}")
      end
      folder = File.info?(File.dirname(path)) || raise Azu::Configuration::BootError.new("The folder of #{SOCKET_VARIABLE} does not exist")
      return if folder.owner_id == LibC.getuid.to_s && folder.permissions.value & 0o077 == 0
      raise Azu::Configuration::BootError.new("The folder of #{SOCKET_VARIABLE} must belong to this user, and no one else may open it (mode 0700)")
    end
  end

  class Configuration
    # How the app talks to its desktop shell. See `Azu::Native::Configuration`.
    getter native : Native::Configuration = Native::Configuration.new

    def check_boot : Nil
      previous_def
      return unless path = Native.socket_path
      Native.check_socket(path)
      if (config = self).responds_to?(:http3) && config.http3.enabled?
        raise BootError.new("A native app opens no network port: turn HTTP/3 off (HTTP3_ENABLED=false)")
      end
    end

    # The host is not used: a native app listens on its private socket.
    def check_bind_host : Nil
      previous_def unless Native.running?
    end
  end

  class App
    private def bring_up(http : HTTP::Server, handlers : Array(HTTP::Handler)) : Nil
      previous_def(http, handlers)
      connect_native_bridge
    rescue e
      http.close unless http.closed?
      @server = nil
      handlers.each(&.next=(nil))
      raise e
    end

    private def bind(http : HTTP::Server) : Nil
      return previous_def(http) unless path = Native.socket_path
      http.bind_unix(path)
      File.chmod(path, 0o600)
    end

    # The app ends with its shell: once the bridge closes, no window is left to serve. Linux also ends the app when
    # the shell dies (the shell asks for it); macOS has no such signal.
    private def connect_native_bridge : Nil
      return unless Native.running? && (path = ENV[Native::BRIDGE_VARIABLE]?.presence)
      Native.connect(UNIXSocket.new(path), ->native_shell_closed)
      Native.ready
    end

    private def native_shell_closed : Nil
      return if draining?
      @config.log.info { "The desktop shell has closed: stopping" }
      begin_shutdown
      close_server
    end

    protected def close_server : Nil
      previous_def
      Native.disconnect if Native.running?
    end

    private def startup_banner(started : Time::Instant) : String
      return previous_def(started) unless Native.running?
      "Native app ready in #{(Time.instant - started).total_milliseconds.round(1)} ms (#{@config.env})"
    end
  end
end
