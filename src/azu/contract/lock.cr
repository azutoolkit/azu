module Azu
  module Contract
    # What `azu.contracts.lock` pins: every contract, every request `validate` rule and the OpenAPI document, each
    # as its text and the SHA-256 of that text. `azu verify` compares `Lock.to_json` with the file and reports any
    # difference as a `spec_mutation` until a person accepts it (`azu contracts:accept`).
    module Lock
      # One promise: `symbol` names it (`Accounts::Transfer#call expects[0]`, `CreateUserRequest.email`,
      # `openapi`), `kind` says what it is (`expects`, `ensures`, `invariant`, `validate`, `openapi`).
      record Entry, symbol : String, kind : String, text : String, sha256 : String do
        include JSON::Serializable

        def self.of(symbol : String, kind : String, text : String) : self
          new(symbol, kind, text, Digest::SHA256.hexdigest(text))
        end
      end

      # Every entry, sorted by symbol. `app` gives the OpenAPI document; its `info` is left out.
      def self.entries(app : App = App.default) : Array(Entry)
        entries = contracts
        entries.concat(validations)
        entries << openapi(app)
        entries.sort_by!(&.symbol)
      end

      # The lockfile's content: `{"v": 1, "entries": [...]}`, one entry per line, so a diff of the file reads
      # entry by entry.
      def self.to_json(app : App = App.default) : String
        String.build do |io|
          io << %({"v": 1, "entries": [\n)
          entries(app).each_with_index do |entry, index|
            io << ",\n" if index > 0
            io << "  " << entry.to_json
          end
          io << "\n]}\n"
        end
      end

      # The clauses of every type that includes `Azu::Contract`.
      def self.contracts : Array(Entry)
        entries = [] of Entry
        {% for type in Azu::Contract.includers %}
          {% unless type.type_vars.size > 0 %}
            entries.concat({{ type }}.__azu_contract_entries)
          {% end %}
        {% end %}
        entries
      end

      # The `validate` rules of every `Azu::Request`, one entry per field. A subclass has entries for the rules it
      # declares itself; the ones it inherits stand under its parent. The text of a field with several `validate`
      # calls has them sorted, so it does not depend on the order in which files are required.
      def self.validations : Array(Entry)
        entries = [] of Entry
        {% begin %}
          {% types = Azu::Request.includers %}
          {% for type in Azu::Request.includers %}
            {% types = types + type.all_subclasses %}
          {% end %}
          {% for type in types.uniq %}
            {% unless type.name == "Azu::BareRequest" || type.type_vars.size > 0 %}
              {% for name, calls in type.constant(:SCHEMA_VALIDATIONS) %}
                entries << Entry.of({{ "#{type.name}.#{name}" }}, "validate", {{ calls.map(&.stringify.gsub(/\s+/, " ")).sort.join(", ") }})
              {% end %}
            {% end %}
          {% end %}
        {% end %}
        entries
      end

      # The OpenAPI document of `app` without `info` (a title or a version is not a promise).
      def self.openapi(app : App) : Entry
        document = JSON.parse(OpenAPI.document(app, OpenAPI::Info.new(title: "", version: "")).to_json).as_h
        document.delete("info")
        Entry.of("openapi", "openapi", document.to_json)
      end
    end
  end
end
