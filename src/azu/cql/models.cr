require "./adapter"

module Azu
  module CQL
    class SchemaAdapter
      # The program's models, read from it while it compiles. They are named as text and never referred to, so that a
      # class that is private to its file does not stop the app from compiling.
      def models : Array(DatabaseAdapter::Model)?
        columns = (tables || [] of DatabaseAdapter::Table).to_h { |table| {table.name, table.columns} }
        declared_models.map do |name, table, scopes, relations|
          table ||= table_name(name)
          DatabaseAdapter::Model.new(name, table, columns[table]? || [] of DatabaseAdapter::Column, scopes, relations)
        end.sort_by!(&.name)
      end

      private def declared_models : Array({String, String?, Array(String), Array(DatabaseAdapter::Relation)})
        found = [] of {String, String?, Array(String), Array(DatabaseAdapter::Relation)}
        {% begin %}
          {% registry = ::CQL::ActiveRecord::AssociationRegistry %}
          {% models = ::CQL::ActiveRecord::Model.includers.select(&.class?) %}
          {% models = (models + models.map(&.all_subclasses).reduce([] of ::NoReturn) { |all, some| all + some }).uniq %}
          {% for model in models.reject { |type| type.abstract? || !type.type_vars.empty? } %}
            {% lineage = [model] + model.ancestors.select(&.class?) %}
            {% table = lineage.map(&.constant("CQL_TABLE_NAME")).find { |name| name } %}
            scopes = [] of String
            {% for method in lineage.map(&.class.methods).reduce([] of ::NoReturn) { |all, some| all + some } %}
              {% if method.name.starts_with?("_scope_") %} scopes << {{ method.name.stringify.gsub(/\A_scope_/, "") }} {% end %}
            {% end %}
            relations = [] of DatabaseAdapter::Relation
            {% for name in registry.constants %}
              {% relation = registry.constant(name) %}
              {% if lineage.any? { |type| type.stringify == relation.constant("OWNER").resolve.stringify } %}
                {% target = relation.constant("TARGET") %}
                relations << DatabaseAdapter::Relation.new({{ relation.constant("ASSOCIATION").id.stringify }}, {{ relation.constant("KIND").id.stringify }}, {{ target && (target.resolve? || target).stringify }})
              {% end %}
            {% end %}
            found << { {{ model.name(generic_args: false).stringify }}, {{ table && table.id.stringify }}, scopes.uniq!, relations }
          {% end %}
        {% end %}
        found
      end

      # The table CQL gives a model that names none (`db_context` in CQL's definition.cr).
      private def table_name(model : String) : String
        name = model.split("::").last.underscore
        case name
        when /[^aeiou]y$/     then "#{name.rchop}ies"
        when /(s|x|z|ch|sh)$/ then "#{name}es"
        else                       "#{name}s"
        end
      end
    end
  end
end
