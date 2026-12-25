require "json"
require "uri"
require "random/secure"

module Azu
  # Native desktop apps: the app runs in a window instead of a browser. See `src/azu/native/native.cr`.
  module Native
    class Error < Exception
    end

    # The private socket the app is served on, set by the desktop shell.
    SOCKET_VARIABLE = "AZU_NATIVE_SOCKET"
    # The socket native calls and events go through, set by the desktop shell.
    BRIDGE_VARIABLE = "AZU_NATIVE_BRIDGE"
    # The folder the app may keep its files in, set by the desktop shell.
    DATA_VARIABLE = "AZU_NATIVE_DATA"
    # `true` when `azu dev` started the shell: the project's own `.env` files win over the values of `boot`.
    DEVELOPMENT_VARIABLE = "AZU_NATIVE_DEV"

    @@person_environment : Hash(String, String)?

    # The environment of the person who opened the app: what it was started with, before `boot` and the project's
    # `.env` files added to it. A program the app starts for that person gets this one, without the app's secrets.
    def self.person_environment : Hash(String, String)
      (@@person_environment || ENV.to_h).reject { |name, _| name.starts_with?("AZU_NATIVE_") }
    end

    # :nodoc:
    def self.person_environment=(@@person_environment : Hash(String, String)?)
    end

    # Whether the desktop shell started this program. The same program is a web server otherwise.
    def self.running? : Bool
      !socket_path.nil?
    end

    def self.development? : Bool
      ENV[DEVELOPMENT_VARIABLE]? == "true"
    end

    def self.socket_path : String?
      ENV[SOCKET_VARIABLE]?.presence
    end

    # Where the app keeps its files, for this person on this computer. Raises outside the desktop shell.
    def self.data_dir : Path
      folder = ENV[DATA_VARIABLE]?.presence || raise Error.new("#{DATA_VARIABLE} is not set: this program was not started by the desktop shell")
      raise Error.new("#{DATA_VARIABLE} must be an absolute path") unless Path[folder].absolute?
      Path[folder]
    end

    # Prepares what a server gets from its deployment and an installed app does not: the environment, secrets and a
    # database file. Call it before `require "azu"`, which reads the environment; it does nothing outside the shell.
    #
    # ```
    # require "azu/env"
    # require "azu/native/boot"
    # Azu::Native.boot(secrets: ["CSRF_SECRET", "SESSION_SECRET"])
    # Azu::Env.load_all
    # require "azu"
    # ```
    #
    # An installed app takes these values from its data folder alone, never from the environment it happened to be
    # started in: a `DATABASE_URL` exported in a terminal must not decide where someone's notes are written. In
    # development a variable that is set is kept.
    #
    # *database* is the file's name in the data folder; nil leaves `DATABASE_URL` alone.
    def self.boot(secrets : Array(String) = [] of String, database : String? = "app.db") : Nil
      return unless running?

      @@person_environment = ENV.to_h
      folder = data_dir
      Dir.mkdir_p(folder, 0o700)
      File.chmod(folder, 0o700)
      return if development?

      ENV["CRYSTAL_ENV"] = "production"
      ENV["DATABASE_URL"] = database_url(folder, database) if database
      kept_secrets(folder, secrets).each { |name, value| ENV[name] = value }
    end

    private def self.database_url(folder : Path, database : String) : String
      raise ArgumentError.new("the database is a file name, not a path: #{database}") if database.empty? || Path[database].basename != database
      "sqlite3://#{URI.encode_path((folder / database).to_s)}"
    end

    # The secrets of this installation: made on the first start, then read back.
    private def self.kept_secrets(folder : Path, names : Array(String)) : Hash(String, String)
      file = folder / "secrets.json"
      kept = File.exists?(file) ? read_secrets(file) : {} of String => String
      missing = names.reject { |name| kept[name]?.presence }
      unless missing.empty?
        missing.each { |name| kept[name] = Random::Secure.hex(32) }
        write_private(file, kept.to_json)
      end
      kept.select(names)
    end

    # New secrets in place of unreadable ones would lock the person out of what the old ones protect.
    private def self.read_secrets(file : Path) : Hash(String, String)
      Hash(String, String).from_json(File.read(file))
    rescue JSON::ParseException
      raise Error.new("#{file} cannot be read. Restore it from a backup, or delete it to start with new secrets (everyone is signed out)")
    end

    # Written beside the file and moved over it, so a crash leaves the old file or the new one.
    private def self.write_private(file : Path, text : String) : Nil
      draft = File.tempfile(".secrets", dir: file.parent.to_s) # mode 0600
      draft << text
      draft.fsync
      draft.close
      File.rename(draft.path, file)
    end
  end
end
