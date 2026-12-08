require "mime"

# :nodoc:
class HTTP::Request
  @path_params : Hash(String, String)? = nil
  @accept : Array(MIME::MediaType)? = nil
  @accept_parsed = false

  # True once `Azu::Handler::CORS`, earlier in the chain, matched the request's `Origin` header against the
  # origins it lists (not a `*` wildcard, which vouches for nobody): `Azu::Handler::CSRF` then skips its own
  # same-origin check for the request. A field, not a header, so a client cannot set it.
  property? cors_allowed : Bool = false

  # True when the query string has more pairs than `upload.max_params`: `query_params` is then empty, and
  # `Azu::Params` answers the request 413 (`Params::Form.query`).
  getter? query_too_large : Bool = false

  # The query parameters, parsed once: a query string with more than `upload.max_params` pairs is not parsed at
  # all (`query_too_large?`), so a flood of `a=&a=&...` costs its bytes and nothing more, whoever reads the
  # parameters first (the router's method override, the negotiation, the error context, an endpoint's `Params`).
  # The empty set answered then is not kept, so `query` and `resource` still carry the string as it was sent
  # (the standard library writes the parsed set back into them), and `query=` judges its new value afresh.
  def query_params : URI::Params
    @query_params || begin
      if (encoded = query) && Azu::Params::Form.too_many?(encoded)
        @query_too_large = true
        URI::Params.new
      else
        @query_too_large = false
        @query_params = uri.query_params
      end
    end
  end

  # The standard library's hook after `query=`: the new value is parsed through the cap, like the first.
  private def update_query_params
    @query_too_large = false
    return unless @query_params
    @query_params = nil
    query_params
  end

  def content_type : MIME::MediaType
    if content = headers["Content-Type"]?
      MIME::MediaType.parse(content)
    else
      MIME::MediaType.parse("text/plain")
    end
  end

  def path_params : Hash(String, String)
    @path_params ||= {} of String => String
  end

  # The path params as written, nil when none were: unlike `path_params`, reading them allocates nothing.
  def path_params? : Hash(String, String)?
    @path_params
  end

  # Nil forgets them: the router writes nil for a route without parameters, which a mounted app's router does after
  # the mount's own route wrote its `mount_path`.
  def path_params=(params : Hash(String, String)?)
    @path_params = params
  end

  # The media ranges of the `Accept` header, best quality first; nil without a header or when no range parses.
  # A client's header is never a reason to fail: a range that does not parse is skipped and a `q` that is not a
  # number (or is outside 0..1) counts as 1.0, the rules `Negotiation` applies. The error pages rely on this: they
  # are rendered from inside `Rescuer`, where a raise would turn any error into an unhandled 500.
  def accept : Array(MIME::MediaType)?
    return @accept if @accept_parsed
    @accept_parsed = true
    @accept = parse_accept
  end

  private def parse_accept : Array(MIME::MediaType)?
    return unless header = headers["Accept"]?
    ranges = header.split(',').compact_map { |range| accept_range(range) }
    return if ranges.empty?

    # The highest quality first; a stable sort keeps the header's order among equals
    ranges.sort_by! { |range| -accept_quality(range) }
  end

  private def accept_range(entry : String) : MIME::MediaType?
    trimmed = entry.strip
    return if trimmed.empty?

    media = MIME::MediaType.parse(trimmed)
    media if media.sub_type.presence
  rescue MIME::Error
    nil
  end

  private def accept_quality(media : MIME::MediaType) : Float64
    quality = media["q"]?.try(&.to_f?)
    quality && quality.finite? ? quality.clamp(0.0, 1.0) : 1.0
  end
end
