module Azu
  module Mailbox
    # Which mailbox takes a mail: the first route that fits.
    class Router
      # An address, a pattern for one, `:all`, or a block that sees the mail.
      alias Pattern = String | Regex | Symbol | Proc(InboundEmail, Bool)

      # :nodoc:
      record Route, pattern : Pattern, name : String, build : Proc(InboundEmail, Base) do
        # What it takes, without the address
        def takes : String
          case pattern
          in String then "an address"
          in Regex  then "a pattern"
          in Proc   then "a block"
          in Symbol then "every mail"
          end
        end
      end

      # :nodoc:
      getter routes = [] of Route

      # Gives mails for *pattern* to the class *to*. An address is compared without regard to case; `Regex` sees it in lower
      # case.
      def route(pattern : Pattern, *, to mailbox : T.class) : Nil forall T
        raise ArgumentError.new("Unknown route #{pattern.inspect}: use :all") if pattern.is_a?(Symbol) && pattern != :all
        pattern = pattern.downcase if pattern.is_a?(String)
        routes << Route.new(pattern, mailbox.name, ->(email : InboundEmail) { mailbox.new(email).as(Base) })
      end

      # :nodoc:
      def find?(email : InboundEmail) : Route?
        addresses = nil
        routes.find do |route|
          case pattern = route.pattern
          in Symbol then true
          in Proc   then pattern.call(email)
          in String then (addresses ||= addresses(email)).includes?(pattern)
          in Regex  then (addresses ||= addresses(email)).any?(&.matches?(pattern))
          end
        end
      end

      # The address the mail was delivered to. The headers say what the sender likes, so they count only when the provider
      # did not name one.
      private def addresses(email : InboundEmail) : Array(String)
        email.recipient.try { |address| [address] } || email.mail.recipients.map(&.email.downcase)
      end
    end

    # Adds routes, the first that fits wins:
    #
    # ```
    # Azu::Mailbox.routing do
    #   route "support@example.org", to: SupportMailbox
    #   route /^reply\+/, to: ReplyMailbox
    #   route :all, to: CatchAllMailbox
    # end
    # ```
    def self.routing(&) : Nil
      with config.router yield
    end

    class Configuration
      getter router : Router = Router.new

      # After this long a mail that is still being processed belongs to a worker that died, and another one takes it.
      property processing_timeout : Time::Span = 1.hour

      # How long finished mails stay: delivered, bounced and failed ones.
      property keep_for : Time::Span = 30.days
    end
  end
end
