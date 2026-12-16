module Azu
  module Vite
    # `config.vite`: where the build is and which entries a boot must find in it.
    class Configuration
      # The directory `Handler::Static` serves.
      property public_directory : String = "public"
      # Vite's `build.outDir`, below the public directory.
      property build_directory : String = "build"
      # Where the built files are served from; defaults to `/<build_directory>/`. Set it for a CDN.
      setter base : String?
      # The file the Vite plugin writes while the dev server runs; it holds the server's URL.
      setter hot_file : String?
      setter manifest_path : String?
      # Entries the boot check looks for in the manifest, so a deploy without its build does not start.
      property entrypoints : Array(String) = [] of String

      @manifest : Manifest?
      @loaded_at : Time?
      @lock = Mutex.new

      def initialize(@strict : Proc(Bool) = -> { Azu.strict_environment? })
      end

      def base : String
        (@base || "/#{build_directory.strip('/')}").chomp('/') + "/"
      end

      def hot_file : String
        @hot_file || File.join(public_directory, "hot")
      end

      def manifest_path : String
        @manifest_path || File.join(public_directory, build_directory, ".vite", "manifest.json")
      end

      # The dev server's origin, when it runs. Never in a strict environment: a `hot` file left in a deploy
      # would make every visitor load scripts from the address it names.
      def dev_server : String?
        return if @strict.call
        url = File.read(hot_file).strip.chomp('/')
        url if url.matches?(%r{\Ahttps?://[^\s"'<>]+\z})
      rescue File::Error
        nil
      end

      # The manifest, read once in a strict environment and whenever the file changed elsewhere.
      def manifest : Manifest
        @lock.synchronize do
          current = @manifest
          next current if current && @strict.call
          modified = File.info?(manifest_path).try(&.modification_time)
          next current if current && modified && modified == @loaded_at
          @loaded_at = modified
          @manifest = Manifest.load(manifest_path)
        end
      end

      def manifest=(manifest : Manifest?) : Manifest?
        @lock.synchronize do
          @loaded_at = nil
          @manifest = manifest
        end
      end

      # What must hold before the server binds: without a dev server, the declared entries are built; in a
      # strict environment the manifest is there even when no entry is declared.
      def check_boot!(strict : Bool) : Nil
        return if dev_server
        return if entrypoints.empty? && !strict
        built = manifest
        missing = entrypoints.reject { |entry| built.entry?(entry) }
        return if missing.empty?
        raise Azu::Configuration::BootError.new("Vite build has no #{missing.join(", ")} (#{manifest_path}): build the frontend before starting")
      rescue ex : Error
        raise Azu::Configuration::BootError.new(ex.message.to_s)
      end
    end
  end

  class Configuration
    getter vite : Vite::Configuration { Vite::Configuration.new(-> { strict_environment? }) }

    def check_boot : Nil
      previous_def
      vite.check_boot!(strict_environment? && Env.environment != "test")
    end
  end
end
