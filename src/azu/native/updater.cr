module Azu
  module Native
    # Installs a newer version of the app. The shell takes it only with the signature of the key named in
    # `tauri.conf.json` (`plugins.updater`), from the addresses named there.
    #
    # ```
    # if update = Azu::Native::Updater.check
    #   Azu::Native::Updater.install { |percent| progress(percent) }
    #   Azu::Native::Updater.restart
    # end
    # ```
    module Updater
      # A version that can be installed.
      record Update, version : String, notes : String?

      # The newer version, or nil. `Unsupported` when the app was built without an updater, `Failed` without a network.
      def self.check(timeout : Time::Span = 30.seconds) : Update?
        answer = Native.call("update.check", timeout: timeout)
        answer["version"]?.try { |version| Update.new(version.as_s, answer["notes"]?.try(&.as_s?)) } if answer.as_h?
      end

      # Downloads and installs the newest version; it runs after `restart`. The block gets the percentage, where the
      # server says how much there is.
      def self.install(&progress : Int32 ->) : Nil
        @@progress = progress
        Native.call("update.install", timeout: nil)
      ensure
        @@progress = nil
      end

      def self.install : Nil
        install { }
      end

      # Closes the app and opens it again.
      def self.restart : Nil
        Native.call("app.restart")
      rescue Disconnected
      end

      @@progress : (Int32 ->)?

      # :nodoc:
      def self.progress(percent : Int32) : Nil
        @@progress.try(&.call(percent))
      end
    end

    on("update") { |data| data["percent"].as_i?.try { |percent| Updater.progress(percent) } }
  end
end
