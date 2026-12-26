module NativeTerminal
  struct Questions::CreateRequest
    include Azu::Request

    getter question : String = ""
    # The end of what is on the screen, when the person ticked the box.
    getter screen : String = ""

    validate question, presence: true, size: 1..4_000
    validate screen, size: 0..20_000
  end
end
