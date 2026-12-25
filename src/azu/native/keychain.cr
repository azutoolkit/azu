module Azu
  module Native
    # Passwords and keys in the system's own store: the keychain of macOS, the Secret Service of a Linux desktop. The
    # app's name keeps them apart from those of other apps.
    #
    # ```
    # Azu::Native::Keychain.set("ai-key", key)
    # Azu::Native::Keychain.get("ai-key") # => the key, or nil
    # ```
    #
    # The system may ask the person to unlock it, so a call waits. A Linux desktop without such a service is `Failed`:
    # nothing is ever written to a plain file instead. Values are in no log and no error message.
    module Keychain
      def self.get(name : String) : String?
        Native.call("keychain.get", {name: check(name)}, timeout: nil).as_s?
      end

      def self.set(name : String, value : String) : Nil
        Native.call("keychain.set", {name: check(name), value: value}, timeout: nil)
      end

      # Deletes it. One that is not there is fine.
      def self.delete(name : String) : Nil
        Native.call("keychain.delete", {name: check(name)}, timeout: nil)
      end

      private def self.check(name : String) : String
        raise ArgumentError.new("a keychain entry needs a name") if name.blank?
        name
      end
    end
  end
end
