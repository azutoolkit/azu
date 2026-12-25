module Azu
  module Native
    # `config.native`: how the app talks to its desktop shell.
    class Configuration
      # How long a native call may take, except one that waits for a person, such as a dialog.
      property call_timeout : Time::Span = 10.seconds
    end
  end
end
