module NativeTerminal::Assistant
  # Asks the model with the key the person typed in the app. It is read from the keychain for each question, so a new
  # key counts at once.
  class KeychainClient < Azu::AI::Client
    def ask(request : Azu::AI::Request) : Azu::AI::Reply
      http.ask(request)
    end

    def stream(request : Azu::AI::Request, handle : Azu::AI::Handle, & : String ->) : Azu::AI::Reply
      http.stream(request, handle) { |text| yield text }
    end

    private def http : Azu::AI::Http
      config = Azu.current_config.ai
      config.api_key = Key.read if Key.needed?
      Azu::AI::Http.new(config)
    end
  end
end
