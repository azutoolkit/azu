module NativeTerminal
  struct Key::UpdateEndpoint
    include Azu::Endpoint(Key::UpdateRequest, Azu::Response::Empty)

    put "/key"

    def call : Azu::Response::Empty
      Assistant::Key.write(update_request.key)
      redirect to: "/", status: 303
    rescue error : Azu::Native::Error
      # On Linux without a keyring service, for example. It is shown below the field, and nothing was kept.
      raise Azu::Response::ValidationError.new({"key" => [error.message || "The keychain did not take it"]})
    end
  end
end
