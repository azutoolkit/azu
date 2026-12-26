# The desktop side of the app: its menu and a shortcut. It runs only in the window (`azu dev --native`, and an installed
# app). See docs/reference/api/native.md in azu.
require "azu/native"

Azu::Native.on_ready do
  Azu::Native.menu do |bar|
    # macOS shows the first menu under the app's name.
    bar.submenu "Native Terminal" do |app|
      app.role :about
      app.separator
      # In a terminal Ctrl+Q is a key for the program in it. So on Linux this entry has no key.
      {% if flag?(:darwin) %}
        app.role :quit
      {% else %}
        app.item("Quit") { Azu::Native.quit }
      {% end %}
    end
    bar.submenu "Terminal" do |terminal|
      terminal.item("New tab", keys: "CmdOrCtrl+Shift+T") { NativeTerminal::CommandChannel.tell("new_tab") }
      terminal.item("Close tab", keys: "CmdOrCtrl+Shift+W") { NativeTerminal::CommandChannel.tell("close_tab") }
      terminal.separator
      terminal.item("Assistant", keys: "CmdOrCtrl+Shift+A") { NativeTerminal::CommandChannel.tell("assistant") }
    end
    # These have Cmd+C, Cmd+V, Cmd+M on macOS, and do not work in the window without a menu. On Linux they would have
    # Ctrl+C, Ctrl+V and Ctrl+M, which a terminal needs for itself: the page copies with Ctrl+Shift+C there.
    {% if flag?(:darwin) %}
      bar.submenu "Edit" do |edit|
        edit.roles :undo, :redo, :separator, :cut, :copy, :paste, :select_all
      end
      bar.submenu "Window" do |window|
        window.roles :minimize, :fullscreen, :close_window
      end
    {% end %}
  end
end

Azu::Native.on_ready do
  # From any other program.
  Azu::Native.shortcut("CmdOrCtrl+Alt+T") { Azu::Native::Window.show }
rescue error : Azu::Native::Unsupported | Azu::Native::Failed
  # Wayland has no such shortcuts, and another program may have these keys. The app is fine without.
  Log.warn { "No shortcut: #{error.message}" }
end
