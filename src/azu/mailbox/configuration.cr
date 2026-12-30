module Azu
  module Mailbox
    # `config.mailbox`: how the app takes mail in.
    class Configuration
      # What `Mailbox.parse` takes when it is given no others.
      property limits : Limits = Limits.new
    end
  end

  class Configuration
    property mailbox : Mailbox::Configuration = Mailbox::Configuration.new
  end
end
