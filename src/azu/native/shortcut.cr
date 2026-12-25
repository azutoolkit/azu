module Azu
  module Native
    @@shortcuts = {} of String => ->

    # Calls the block when *keys*, such as `CmdOrCtrl+Shift+N`, are pressed in any program. Keys for the app's own
    # window belong in the menu.
    #
    # Raises `Failed` when another program has the keys, `Unsupported` where the system does not offer this: Linux with
    # Wayland.
    def self.shortcut(keys : String, &action : ->) : Nil
      call("shortcut.set", {keys: keys})
      @@lock.synchronize { @@shortcuts[keys] = action }
    end

    def self.remove_shortcut(keys : String) : Nil
      call("shortcut.remove", {keys: keys})
      @@lock.synchronize { @@shortcuts.delete(keys) }
    end

    on("shortcut") do |data|
      @@lock.synchronize { @@shortcuts[data["keys"].as_s]? }.try(&.call)
    end
  end
end
