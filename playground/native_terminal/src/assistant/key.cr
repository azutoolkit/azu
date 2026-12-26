module NativeTerminal::Assistant
  # The person's key for the model, in the system's keychain. The page can set and forget it, never read it.
  module Key
    NAME = "ai-key"

    def self.read : String?
      Azu::Native::Keychain.get(NAME)
    end

    def self.write(key : String) : Nil
      Azu::Native::Keychain.set(NAME, key)
    end

    def self.forget : Nil
      Azu::Native::Keychain.delete(NAME)
    end

    # A model server on this computer (AI_PROVIDER=custom) is asked without one.
    def self.needed? : Bool
      !Azu.current_config.ai.provider.custom?
    end
  end
end
