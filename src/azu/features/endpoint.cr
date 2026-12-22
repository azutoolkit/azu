module Azu
  module Endpoint(Request, Response)
    # Answers `404` unless the flag is on, before `call` runs. `for:` is evaluated in the endpoint for each
    # request: `require_feature :beta_search, for: current_user_id`.
    macro require_feature(name, for scope = nil)
      before_action :__require_feature_{{ name.id }}

      private def __require_feature_{{ name.id }} : Nil
        return if ::Azu::Features.active?({{ name.id.stringify }}, for: {{ scope }})
        raise ::Azu::Response::NotFound.new(context.request.path)
      end
    end
  end
end
