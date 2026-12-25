module Azu
  module Native
    # The app's window.
    module Window
      # Brings the window to the front, also when it was minimized or hidden.
      def self.show : Nil
        Native.call("window.show")
      end

      def self.hide : Nil
        Native.call("window.hide")
      end

      def self.title=(title : String) : Nil
        Native.call("window.title", {title: title})
      end

      # Opens a page of the app in the window, such as `/notes/new`, and shows it.
      def self.visit(path : String) : Nil
        raise ArgumentError.new("a page of the app starts with one /, unlike #{path}") if !path.starts_with?('/') || path.starts_with?("//")
        Native.call("window.visit", {path: path})
      end
    end

    # Closes the app, as its window would.
    def self.quit : Nil
      call("app.quit")
    rescue Disconnected
    end
  end
end
