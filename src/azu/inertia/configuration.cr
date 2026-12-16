module Azu
  module Inertia
    # `config.inertia`.
    class Configuration
      alias Shared = Proc(HTTP::Server::Context, Hash(String, JSON::Any))

      # The template a first visit renders. It prints `{{ inertia_root }}` where the app mounts.
      property root_template : String = "app.jinja"
      # The id of the element the client mounts on.
      property root_id : String = "app"
      # The asset version. Unset, it is a digest of the build manifest, so a new build makes clients reload.
      setter version : String?
      # The file whose content stands for the build (Vite's manifest).
      property manifest_path : String = "public/build/.vite/manifest.json"
      setter flash : Flash?
      # Signs the cookie the default flash keeps validation errors in.
      setter secret : String?

      @shared = [] of Shared
      @digest : {Time, String}?
      @lock = Mutex.new

      def flash : Flash
        @flash ||= Flash::Cookie.new(-> { secret })
      end

      def secret : String
        @secret ||= Env.secret("INERTIA_SECRET")
      end

      # Props every page gets, computed per request. The block returns a JSON object (a NamedTuple or a Hash);
      # a page's own prop of the same name wins.
      def share(&block : HTTP::Server::Context -> T) : Nil forall T
        @shared << Shared.new do |context|
          JSON.parse(block.call(context).to_json).as_h? || raise ArgumentError.new("config.inertia.share must return a JSON object, not #{T}")
        end
      end

      def shared(context : HTTP::Server::Context) : Hash(String, JSON::Any)
        @shared.each_with_object({} of String => JSON::Any) { |share, props| props.merge!(share.call(context)) }
      end

      def version : String
        @version || manifest_digest
      end

      private def manifest_digest : String
        modified = File.info?(manifest_path).try(&.modification_time)
        return "" unless modified
        @lock.synchronize do
          cached = @digest
          next cached[1] if cached && cached[0] == modified
          digest = Digest::SHA1.hexdigest(File.read(manifest_path))
          @digest = {modified, digest}
          digest
        end
      rescue File::Error
        ""
      end
    end
  end

  class Configuration
    getter inertia : Inertia::Configuration = Inertia::Configuration.new
  end
end
