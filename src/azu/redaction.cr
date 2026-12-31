require "./env"

module Azu
  # What the dashboard's stores keep of a request, a statement or an error while the app runs outside development
  # (`Dev::Observation`): enough to find a problem, and as little as possible of what people sent. Values are replaced
  # before anything is stored, not when it is shown.
  #
  # A path, a statement and a cache key are rebuilt from parts known to be harmless. A message of an exception is free
  # text: `text` takes out what looks like a credential, an address or a value, and cannot promise more.
  module Redaction
    extend self

    VALUE = "[value]"

    # The parts of a path that are shown: words, a version, a short number, a UUID, a file.
    PATH_PART = /\A(?:[a-z]+(?:[_-][a-z]+)*|v\d{1,3}|\d{1,9}|[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|[a-z]+(?:[_-][a-z]+)*\.[a-z]{1,5}|)\z/i
    # Longer words are more likely to be a token than a name.
    PATH_PART_SIZE = 40

    # After one of these comes something that lets its bearer in, whatever it looks like.
    LETS_IN = /reset|invit|confirm|verif|activat|unsubscribe|magic|share|login|code/i

    # A request's target without its query, and without the parts that could be somebody's.
    def path(target : String) : String
      previous = ""
      target.partition(/[?#]/).first.split('/').join('/') do |part|
        secret = previous.matches?(LETS_IN) || previous.matches?(Env::SENSITIVE)
        shown = shown?(part, secret) ? part : VALUE
        previous = part
        shown
      end
    end

    # A word stays after one of `LETS_IN` too: `/login/new`, `/password/edit`.
    private def shown?(part : String, secret : Bool) : Bool
      return false if part.size > PATH_PART_SIZE || !part.matches?(PATH_PART)
      !secret || part.size <= 12 && part.matches?(/\A[a-z_-]*\z/i)
    end

    BEARER = /\b(Bearer|Basic|DPoP)\s+[\w.~+\/=-]+/i
    EMAIL  = /[^\s@<>"'(),;:]+@[^\s@<>"'(),;:]+/
    # `Key (email)=(ada@example.com) already exists`, of PostgreSQL.
    TUPLE = /=\s*\([^)]*\)/
    # Without a closing quote it goes on to the end: the text may have been cut. An apostrophe within a word is no quote.
    QUOTED = /"(?:[^"\\]|\\.)*(?:"|\\?\z)|(?<!\w)'(?:[^'\\]|\\.|'(?=\w))*(?:'|\\?\z)/
    # `password: "hunter2"`, `token=abc`, `"api_key" => "x"`.
    NAMED  = /([\w-]+)(["']?\s*(?:=>|[=:])\s*)(#{QUOTED}|[^\s,;&)}\]]+)/
    TOKEN  = /(?=[\w.+\/=-]*\d)(?=[\w.+\/=-]*[a-z])[\w.+\/=-]{20,}/i
    NUMBER = /\d(?:[ -]?\d){9,}/
    # The quoted name of a class says what failed; a quoted word may be anybody's.
    CLASS_NAME = /\A.[A-Z]\w*(?:::[A-Z]\w*)+.\z/

    TEXT_SIZE = 500

    # The first lines of a message without what looks like a credential, an address, a long number or a quoted value.
    def text(message : String) : String
      QueryAnalysis.canonical_error(message).try { |known| return known }
      clean = Env.redact_url(message[0, TEXT_SIZE * 2].scrub).gsub(BEARER, "\\1 #{Env::REDACTED}").gsub(TUPLE, "=(#{VALUE})")
      clean = clean.gsub(NAMED) { |pair, match| match[1].matches?(Env::SENSITIVE) ? "#{match[1]}#{match[2]}#{Env::REDACTED}" : pair }
      clean = clean.gsub(EMAIL, "[address]").gsub(QUOTED) { |quoted| quoted.matches?(CLASS_NAME) ? quoted : VALUE }
      clean.gsub(TOKEN) { |token| located?(token) ? token : "[key]" }.gsub(NUMBER, "[number]")[0, TEXT_SIZE]
    end

    def text(message : Nil) : Nil
    end

    # A file of the source, which is as long as a key and has digits when it names a line or a version.
    private def located?(token : String) : Bool
      token.includes?(".cr")
    end

    # A request's id, which a visitor may have made up: only one that has the form of an id.
    def id(id : String) : String
      id.size <= 64 && id.matches?(/\A[\w.:-]+\z/) ? id : VALUE
    end

    # The namespace of a cache key (`users:42:profile` is `users:[value]`).
    def cache_key(key : String) : String
      key.match(/\A([a-z][a-z_-]{0,40})([:\/.])/i).try { |found| "#{found[1]}#{found[2]}#{VALUE}" } || VALUE
    end
  end
end
