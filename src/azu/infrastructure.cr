require "./env"
require "./configuration"
require "./instrumentation"

module Azu
  # Declares what the application needs beside its own code: databases, Redis servers and secrets.
  #
  # ```
  # Azu.infrastructure do
  #   database :main, url: "DATABASE_URL", engine: :postgres
  #   redis :jobs, url: "REDIS_URL"
  #   secret "STRIPE_KEY"
  # end
  # ```
  #
  # `url:` and `secret` name a variable of the environment, never a value. `App#start` checks them before it binds (see
  # `Infrastructure.check_boot!`), the development catalog lists them, and tools such as Flint read them from the source.
  # For that every argument is a literal, which the compiler checks.
  macro infrastructure(&block)
    {% calls = block.body.is_a?(Expressions) ? block.body.expressions : [block.body] %}
    {% for call in calls %}
      {% unless call.is_a?(Call) && call.receiver.is_a?(Nop) && %w[database redis secret].includes?(call.name.stringify) %}
        {% call.raise "Azu.infrastructure takes `database`, `redis` and `secret`, not `#{call}`" %}
      {% end %}
      {% call.raise "Azu.infrastructure: `#{call.name}` takes one name first, then `url:` and `engine:`" if call.args.size != 1 %}
      {% values = call.args + (call.named_args.is_a?(Nop) ? [] of Nil : call.named_args.map(&.value)) %}
      {% for value in values %}
        {% unless value.is_a?(SymbolLiteral) || value.is_a?(StringLiteral) %}
          {% value.raise "Azu.infrastructure is read from the source too, so `#{value}` must be a symbol or a string" %}
        {% end %}
      {% end %}
      ::Azu::Infrastructure.{{ call }}
    {% end %}
  end

  # What `Azu.infrastructure` declared.
  module Infrastructure
    enum Kind
      Database
      Redis
      Secret
    end

    enum Engine
      Postgres
      Mysql
      Sqlite

      # The schemes a URL of this database starts with.
      def schemes : Array(String)
        case self
        in .postgres? then %w[postgres postgresql]
        in .mysql?    then %w[mysql]
        in .sqlite?   then %w[sqlite3 sqlite]
        end
      end
    end

    # `variable` is the name of the environment variable that holds the address or the secret.
    record Resource, kind : Kind, name : String, variable : String, engine : Engine? = nil do
      def schemes : Array(String)
        return %w[redis rediss] if kind.redis?
        engine.try(&.schemes) || [] of String
      end

      # Whether the address in *value* is one of this kind. Anything is for a secret and for a database without `engine:`.
      def fits?(value : String) : Bool
        schemes.empty? || schemes.includes?(value.partition(':').first.downcase)
      end
    end

    NAME     = /\A[a-z][a-z0-9_]{0,29}\z/
    VARIABLE = /\A[A-Za-z_][A-Za-z0-9_]*\z/

    @@resources = [] of Resource
    @@mutex = Mutex.new

    # In the order they were declared.
    def self.resources : Array(Resource)
      @@mutex.synchronize { @@resources.dup }
    end

    def self.database(name : Symbol | String, *, url : String, engine : Engine? = nil) : Nil
      declare(Resource.new(Kind::Database, name.to_s, url, engine))
    end

    def self.redis(name : Symbol | String, *, url : String) : Nil
      declare(Resource.new(Kind::Redis, name.to_s, url))
    end

    def self.secret(variable : String) : Nil
      declare(Resource.new(Kind::Secret, variable, variable))
    end

    private def self.declare(resource : Resource) : Nil
      # The message does not repeat the text: it may be the address itself, with its password.
      raise ArgumentError.new("Azu.infrastructure: #{resource.kind.to_s.downcase} takes the name of an environment variable, such as DATABASE_URL, not its value") unless resource.variable.matches?(VARIABLE)
      raise ArgumentError.new("Azu.infrastructure: #{resource.name.inspect} is not a name of lower-case letters, digits and underscores") unless resource.kind.secret? || resource.name.matches?(NAME)
      @@mutex.synchronize do
        raise ArgumentError.new("Azu.infrastructure: #{resource.name} is declared twice") if @@resources.any? { |known| known.name == resource.name }
        @@resources << resource
      end
      Env.require_at_boot(resource.variable)
    end

    # Forgets every declaration; for specs. `Env.reset_required_at_boot!` forgets the variables.
    def self.reset! : Nil
      @@mutex.synchronize { @@resources.clear }
    end

    # The declared variables that hold an address of another kind than declared, in words and without the address.
    def self.misfits : Array(String)
      resources.compact_map do |resource|
        value = Env.fetch?(resource.variable)
        next if value.nil? || resource.fits?(value)
        "#{resource.variable} is not the address of a #{resource.engine.try(&.to_s.downcase) || "redis"} server (#{resource.schemes.first}://...), which #{resource.name} is declared as"
      end
    end

    # An address of the wrong kind raises `Configuration::BootError` when *strict* and is a warning otherwise. A variable
    # that is not set is `Env.check_required_at_boot!`'s to report; `App#start` calls both.
    def self.check_boot!(strict : Bool) : Nil
      wrong = misfits
      return if wrong.empty?
      raise Configuration::BootError.new(wrong.join("; ")) if strict
      Log.for("azu.infrastructure").warn { wrong.join("; ") }
    end

    def self.catalog : Array(Instrumentation::CatalogEntry)
      resources.map do |resource|
        facts = {"kind" => resource.kind.to_s.downcase, "variable" => resource.variable, "set" => Env.fetch?(resource.variable) ? "yes" : "no"}
        resource.engine.try { |engine| facts["engine"] = engine.to_s.downcase }
        Instrumentation::CatalogEntry.new(resource.name, facts)
      end
    end
  end

  Instrumentation.catalog("infrastructure") { Infrastructure.catalog }
end
