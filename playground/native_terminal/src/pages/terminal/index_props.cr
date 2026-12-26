module NativeTerminal
  # The props of frontend/pages/Terminal/Index.jsx.
  struct Terminal::IndexProps
    include JSON::Serializable

    # Whether the assistant is asked with a key, and whether there is one.
    getter? key_needed : Bool
    getter? key_kept : Bool
    # Why the keychain could not be read.
    getter keychain_problem : String?

    def initialize(@key_needed : Bool, @key_kept : Bool, @keychain_problem : String? = nil)
    end
  end
end
