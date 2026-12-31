require "../env"
require "../infrastructure"

module Azu
  module Dev
    # The variables an app is configured with, for the dashboard's Config tab: which are set and where each comes from,
    # and a way to save another value in the project's git-ignored `.env` files.
    #
    # `all` holds no value: one is read by `reveal`, for one name at a time, and only of a variable listed here. The
    # rest of the process environment (`PATH`, the shell's tokens) is never named.
    class Settings
      LOCAL = ".env.local"
      BASE  = ".env"
      NAME  = /\A[A-Za-z_][A-Za-z0-9_]*\z/

      class Refused < Exception
      end

      # A value the process was started with wins over the files, so there a restart does not help.
      #
      # *origin* is the file that decides the variable, "environment" for one the process was started with, or nil while
      # it is not set. *restart* is true when the files say something else than the running app has.
      record Setting, name : String, set : Bool, secret : Bool, origin : String?, restart : Bool, required : Bool

      @@lock = Mutex.new

      def initialize(@dir : String = Dir.current)
      end

      # Why a file could not be read, after `all`: what it says is missing from the list.
      getter problems = [] of String

      # Secrets first, then by name.
      def all : Array(Setting)
        files = read_files(lenient: true)
        names(files).map { |name| setting(name, files) }.sort_by! { |setting| {setting.secret ? 0 : 1, setting.name} }
      end

      # The value the running app has, or else the one in the files.
      def reveal(name : String) : String
        files = read_files(lenient: true)
        raise Refused.new("#{name} is not a setting of this app") unless names(files).includes?(name)
        ENV[name]? || from_files(name, files).try(&.last) || raise Refused.new("#{name} is not set")
      end

      # Saves *value* and answers the file it is in: `.env` when that is what decides the variable now, `.env.local`
      # otherwise. The running app keeps the value it started with. Refuses a file git would commit.
      def save(name : String, value : String) : String
        check!(name, value)
        @@lock.synchronize do
          file = from_files(name, read_files).try(&.first) == BASE ? BASE : LOCAL
          path = File.join(@dir, file)
          raise Refused.new("#{file} is not ignored by git, so the value could be committed: add it to .gitignore first") if committed?(file)
          write(path, Env.assign(File.file?(path) ? File.read(path) : "", name, value, file))
          file
        end
      end

      # Saves a new random value, which is not shown.
      def generate(name : String) : String
        save(name, Random::Secure.hex(32))
      end

      private def check!(name : String, value : String) : Nil
        raise Refused.new("A setting is named with letters, digits and underscores, such as API_KEY") unless name.matches?(NAME)
        raise Refused.new("#{name} changes how processes start: set it in your shell, not in a file") if Env.unsafe_name?(name)
        raise Refused.new("Type a value: an empty one would hide the app's default") if value.empty?
        resource = Infrastructure.resources.find { |declared| declared.variable == name }
        return if resource.nil? || resource.fits?(value)
        raise Refused.new("#{name} is declared as the address of #{resource.name}, which starts with #{resource.schemes.join(" or ", &.+("://"))}")
      end

      # What the project's files name, what the app says it needs, and what `.env.example` asks for.
      private def names(files : Array({String, Hash(String, String)})) : Set(String)
        names = Env.required_at_boot.to_set.concat(Infrastructure.resources.map(&.variable)).concat(Env.generated_secrets)
        files.each { |_, vars| names.concat(vars.keys) }
        names.concat((read(".env.example") rescue {} of String => String).keys)
        names.reject! { |name| Env.unsafe_name?(name) }
      end

      private def setting(name : String, files : Array({String, Hash(String, String)})) : Setting
        running, saved = ENV[name]?.presence, from_files(name, files)
        value = saved.try(&.last).presence
        origin = !value.nil? && (running.nil? || running == value || Env.from_file?(name)) ? saved.try(&.first) : (running && "environment")
        secret = name.matches?(Env::SENSITIVE) || [running, value].any? { |text| text && Env.redact_url(text) != text }
        Setting.new(name, !(running || value).nil?, secret, origin, restart: !value.nil? && running != value, required: Env.required_at_boot.includes?(name))
      end

      # The file that decides *name* and the value in it.
      private def from_files(name : String, files : Array({String, Hash(String, String)})) : {String, String}?
        files.each { |file, vars| vars[name]?.try { |value| return {file, value} } }
      end

      # The strongest first, as `Env.load_all` reads them.
      private def read_files(lenient : Bool = false) : Array({String, Hash(String, String)})
        [LOCAL, ".env.#{Env.environment}", BASE].map do |file|
          {file, read(file)}
        rescue ex : Refused
          raise ex unless lenient
          @problems << ex.message.to_s
          {file, {} of String => String}
        end
      end

      private def read(file : String) : Hash(String, String)
        path = File.join(@dir, file)
        File.file?(path) && File.size(path) <= Env::MAX_FILE_SIZE ? Env.parse(File.read(path), file) : {} of String => String
      rescue ex : Env::ParseError
        raise Refused.new(ex.message)
      end

      # Whether git would take the file into a commit. A folder that is no repository has nothing to commit to.
      private def committed?(file : String) : Bool
        inside = Process.run("git", ["rev-parse", "--is-inside-work-tree"], chdir: @dir)
        return false unless inside.success?
        tracked = Process.run("git", ["ls-files", "--error-unmatch", "--", file], chdir: @dir).success?
        tracked || !Process.run("git", ["check-ignore", "-q", "--", file], chdir: @dir).success?
      rescue File::Error
        raise Refused.new("git was not found, so #{file} cannot be checked for being ignored") if Dir.exists?(File.join(@dir, ".git"))
        false
      end

      # In one step, and readable by its owner only: a reader finds the old file or the new one. A linked file stays a link.
      private def write(path : String, text : String) : Nil
        path = File.realpath(path) if File.exists?(path)
        draft = File.tempfile(".env", ".local", dir: File.dirname(path)) do |file| # made for its owner only
          file.print text
          file.fsync
        end
        File.rename(draft.path, path)
      rescue ex : File::Error
        draft.try { |file| File.delete?(file.path) }
        raise Refused.new("#{File.basename(path)} cannot be written: #{ex.os_error.try(&.message) || "no permission"}")
      end
    end
  end
end
