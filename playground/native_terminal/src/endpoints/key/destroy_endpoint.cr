module NativeTerminal
  struct Key::DestroyEndpoint
    include Azu::Endpoint(Key::DestroyRequest, Azu::Response::Empty)

    delete "/key"

    def call : Azu::Response::Empty
      Assistant::Key.forget
      redirect to: "/", status: 303
    end
  end
end
