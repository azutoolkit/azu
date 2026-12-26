module NativeTerminal
  # Tells the page which entry of the menu was chosen: the menu lives in the app, the tabs in the page.
  class CommandChannel < Azu::Channel
    TOPIC = "commands"

    ws "/commands"

    def self.tell(command : String) : Nil
      Azu::PubSub.broadcast(TOPIC, command)
    end

    def on_connect
      subscribe TOPIC
    end

    def on_message(message : String)
    end

    def on_binary(binary : Bytes)
    end

    def on_ping(message : String)
    end

    def on_pong(message : String)
    end

    def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
    end
  end
end
