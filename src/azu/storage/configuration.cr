module Azu
  module Storage
    # `config.storage`: where files are kept.
    #
    # | `STORAGE_URL` | Service |
    # |---|---|
    # | `disk:storage`, `disk:/var/lib/app` | a directory |
    # | `s3://bucket?region=eu-west-1` | Amazon S3, with `require "azu/storage/s3"` |
    # | `s3://bucket?region=auto&endpoint=https://account.r2.cloudflarestorage.com` | what speaks S3's protocol: R2, MinIO |
    # | `gcs://bucket` | Google Cloud Storage, with `require "azu/storage/gcs"` |
    # | `memory:` | the process, for specs |
    #
    # Without it files are kept in memory in the test environment and in the directory `storage` elsewhere; a strict
    # environment (production, staging) then refuses to boot.
    class Configuration
      @services = {} of String => Service
      @service : Service?
      @lock = Mutex.new(:reentrant)
      @chosen = false

      # The `Cache-Control` of a file that goes through the app (`Blob#proxy_path`). A cache that others use too, a CDN, needs
      # `"public, max-age=31536000, immutable"`; say so only when every such file may be seen by who has its address.
      property proxy_cache_control : String = "private, max-age=3600"

      # Signs the addresses of files, from `STORAGE_SECRET`. Another one makes every address invalid.
      property secret : String { Env.secret("STORAGE_SECRET", Azu.strict_environment?) }

      # :nodoc:
      # The app that answers for the files, once `Storage.app` has built it.
      property serving : App?

      # The service new files go to.
      def service : Service
        @lock.synchronize { @service ||= add(Configuration.service_from(Env.fetch?("STORAGE_URL"))) }
      end

      def service=(service : Service) : Service
        @lock.synchronize do
          @chosen = true
          @service = add(service)
        end
      end

      # Makes *service* known by its name, for files that are kept there: `config.storage["archive"]`.
      def add(service : Service) : Service
        @lock.synchronize { @services[service.name] = service }
      end

      # The service with this name; the app's own is one of them. Raises `ServiceError`.
      def [](name : String) : Service
        self[name]? || raise ServiceError.new("There is no storage service with this name: add it with config.storage.add")
      end

      def []?(name : String) : Service?
        @lock.synchronize do
          service
          @services[name]?
        end
      end

      # :nodoc:
      # Every service it knows, for the development dashboard; the app's own first.
      def services : Array(Service)
        @lock.synchronize { [service] + @services.values.reject(&.same?(service)) }
      end

      # A process that runs specs: `CRYSTAL_ENV=test`, or `pipeline`, the name CI gives the same thing.
      def self.test_process? : Bool
        Env.environment.in?("test", "pipeline")
      end

      def self.service_from(url : String?) : Service
        return test_process? ? Service::Memory.new : Service::Disk.new("storage") if url.nil? || url.blank?
        scheme, _, rest = url.partition(':')
        case scheme
        when "memory" then Service::Memory.new
        when "disk"   then Service::Disk.new(rest.lchop("//"))
        else               other_service(scheme, url)
        end
      rescue ex : ArgumentError | URI::Error
        raise Azu::Configuration::BootError.new("STORAGE_URL: #{ex.message}")
      end

      private def self.other_service(scheme : String, url : String) : Service
        if build = Service::SCHEMES[scheme]?
          return build.call(URI.parse(url))
        end
        raise ArgumentError.new(%(add `require "azu/storage/#{scheme}"` to use #{scheme}:)) if Service::OPTIONAL.includes?(scheme)
        raise ArgumentError.new("it starts with disk:, s3://, gcs:// or memory:")
      end

      # What must hold before the server binds: a setting that can be used, and in a strict environment a place that was
      # chosen and outlives the process.
      def check_boot!(strict : Bool) : Nil
        service
        return unless strict
        secret if serving
        return if service.durable? && (@chosen || Env.fetch?("STORAGE_URL").presence)
        raise Azu::Configuration::BootError.new("Uploaded files would be lost: set STORAGE_URL (s3://bucket?region=eu-west-1, gcs://bucket, or disk:/path on a volume) or config.storage.service")
      end
    end
  end

  class Configuration
    property storage : Storage::Configuration = Storage::Configuration.new

    # Adds storage to the boot checks. A test process is exempt whatever `env` a spec gave this configuration.
    def check_boot : Nil
      previous_def
      storage.check_boot!(strict_environment? && !Storage::Configuration.test_process?)
    end
  end

  Instrumentation.storage_services = ->(config : Configuration) do
    storage = config.storage
    storage.services.map do |service|
      Instrumentation::StorageService.new(service.name, service.class.name.lchop("Azu::Storage::"), service.same?(storage.service), service.durable?)
    end
  end
end
