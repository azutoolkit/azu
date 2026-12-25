module Azu
  module Native
    # The entries of a menu, for `Native.menu` and `Native.tray`.
    #
    # ```
    # Azu::Native.menu do |bar|
    #   bar.submenu "File" do |file|
    #     file.item("New note", keys: "CmdOrCtrl+N") { Azu::Native::Window.visit("/notes/new") }
    #     file.separator
    #     file.role :quit
    #   end
    #   bar.submenu "Edit" do |edit|
    #     edit.roles :undo, :redo, :separator, :cut, :copy, :paste, :select_all
    #   end
    # end
    # ```
    class Menu
      # What the system does by itself, with its own name and keys where it has them. macOS needs the entries of
      # "Edit" in the menu for their keys to work in a page.
      enum Role
        About
        Quit
        Undo
        Redo
        Cut
        Copy
        Paste
        SelectAll
        Minimize
        Maximize
        Fullscreen
        Hide
        HideOthers
        ShowAll
        CloseWindow
        Separator
      end

      private record Item, id : String, text : String, keys : String?, enabled : Bool, checked : Bool?, items : Array(Item)?, role : String? do
        include JSON::Serializable
      end

      # :nodoc:
      getter items = [] of Item
      # :nodoc:
      getter actions : Hash(String, ->)

      # :nodoc:
      def initialize(@actions = {} of String => ->)
      end

      # An entry that calls the block. *checked* makes it one with a check mark.
      def item(text : String, *, keys : String? = nil, enabled : Bool = true, checked : Bool? = nil, &action : ->) : Nil
        id = "item-#{@actions.size + 1}"
        @actions[id] = action
        @items << Item.new(id, text, keys, enabled, checked, nil, nil)
      end

      def submenu(text : String, *, enabled : Bool = true, & : Menu ->) : Nil
        menu = Menu.new(@actions)
        yield menu
        @items << Item.new("", text, nil, enabled, nil, menu.items, nil)
      end

      def role(role : Role) : Nil
        @items << Item.new("", "", nil, true, nil, nil, role.to_s.underscore)
      end

      def roles(*roles : Role) : Nil
        roles.each { |role| role(role) }
      end

      def separator : Nil
        role(:separator)
      end
    end

    @@menu_actions = {} of String => ->
    @@tray_actions = {} of String => ->

    # Sets the app's menu: the menu bar on macOS, the bar of the window on Linux. Call it again to change it.
    def self.menu(& : Menu ->) : Nil
      menu = Menu.new
      yield menu
      call("menu.set", {items: menu.items})
      @@lock.synchronize { @@menu_actions = menu.actions }
    end

    # Puts the app in the system's tray, with the app's icon and a menu. Call it again to change it. Not every Linux
    # desktop shows one: offer nothing there that is nowhere else.
    def self.tray(tooltip : String? = nil, & : Menu ->) : Nil
      menu = Menu.new
      yield menu
      call("tray.set", {tooltip: tooltip, items: menu.items})
      @@lock.synchronize { @@tray_actions = menu.actions }
    end

    def self.remove_tray : Nil
      call("tray.remove")
    end

    # :nodoc:
    def self.menu_action(tray : Bool, id : String) : ->?
      @@lock.synchronize { (tray ? @@tray_actions : @@menu_actions)[id]? }
    end

    on("menu") { |data| menu_action(false, data["id"].as_s).try(&.call) }
    on("tray") { |data| menu_action(true, data["id"].as_s).try(&.call) }
  end
end
