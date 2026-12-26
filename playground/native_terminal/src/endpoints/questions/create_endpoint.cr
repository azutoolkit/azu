module NativeTerminal
  # Streams the model's answer. Leaving the page, or its Stop button, ends the call to the provider.
  struct Questions::CreateEndpoint
    include Azu::Endpoint(Questions::CreateRequest, Azu::Response::EventStream)

    post "/questions"

    def call : Azu::Response::EventStream
      prompt = Assistant::Prompt.for(create_request.question, create_request.screen)
      Azu::AI.events(prompt, system: Assistant::Prompt::SYSTEM)
    end
  end
end
