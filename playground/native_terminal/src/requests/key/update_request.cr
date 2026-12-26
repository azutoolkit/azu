module NativeTerminal
  struct Key::UpdateRequest
    include Azu::Request

    getter key : String = ""

    validate key, presence: true, size: 1..500, match: /\A[\x21-\x7E]+\z/
  end
end
