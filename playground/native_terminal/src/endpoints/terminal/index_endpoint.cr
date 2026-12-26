module NativeTerminal
  struct Terminal::IndexEndpoint
    include Azu::Endpoint(Terminal::IndexRequest, Azu::Inertia::Response(Terminal::IndexProps))

    get "/"

    def call : Azu::Inertia::Response(Terminal::IndexProps)
      Azu::Inertia.render "Terminal/Index", props
    end

    private def props : Terminal::IndexProps
      needed = Assistant::Key.needed?
      Terminal::IndexProps.new(needed, needed && !Assistant::Key.read.nil?)
    rescue error : Azu::Native::Error
      Terminal::IndexProps.new(true, false, error.message)
    end
  end
end
