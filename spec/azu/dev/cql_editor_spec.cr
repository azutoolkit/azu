require "../../spec_helper"
require "sqlite3"
require "../../../src/azu/dev/dev"
require "../../../src/azu/cql"

# Declaring a schema attaches it to the dashboard of the whole process: the other specs keep the one they had.
private ATTACHED    = Azu::QueryStore.instance.adapter
CqlEditorDB = Azu::CQL.schema(:cql_editor_spec, "sqlite3::memory:") do
  table :keepers do
    primary :id, Int64
    column :name, String
  end
  table :cages do
    primary :id, Int64
    column :keeper_id, Int64
    column :label, String, null: true
  end
end

Azu::QueryStore.instance.adapter = ATTACHED

module CqlEditorZoo
  class Keeper
    include CQL::ActiveRecord::Model(Int64)
    db_context CqlEditorDB, :keepers
    property name : String
    has_many :cages, CqlEditorZoo::Cage, foreign_key: :keeper_id
    scope :ada, -> { where(name: "Ada") }

    def initialize(@name : String)
    end
  end

  # Its table is left to CQL to name.
  class Cage
    include CQL::ActiveRecord::Model(Int64)
    db_context CqlEditorDB
    property keeper_id : Int64
    property label : String?
    belongs_to :keeper, CqlEditorZoo::Keeper, foreign_key: :keeper_id

    def initialize(@keeper_id : Int64)
    end
  end
end

# Only this file can refer to it; the adapter names it all the same.
private class HiddenKeeper
  include CQL::ActiveRecord::Model(Int64)
  db_context CqlEditorDB, :keepers
  property name : String

  def initialize(@name : String)
  end
end

private def suggested(kind : String) : Array(String)
  script = File.read("src/azu/dev/dev_dashboard/cql.js")
  script[/^    #{kind}: [`']([^`']+)[`']/m, 1].split
end

describe "What the CQL Runner's editor suggests" do
  it "names the models with their columns, scopes and relations" do
    models = Azu::CQL::SchemaAdapter.new(CqlEditorDB).models.not_nil!
    keeper = models.find! { |model| model.name == "CqlEditorZoo::Keeper" }
    keeper.table.should eq "keepers"
    keeper.columns.map { |column| {column.name, column.type} }.should eq [{"id", "BIGINT"}, {"name", "TEXT"}]
    keeper.scopes.should eq ["ada"]
    keeper.relations.map { |one| {one.name, one.kind, one.model} }.should eq [{"cages", "has_many", "CqlEditorZoo::Cage"}]

    cage = models.find! { |model| model.name == "CqlEditorZoo::Cage" }
    cage.table.should eq "cages"
    cage.columns.map(&.name).should eq %w[id keeper_id label]
    cage.scopes.should be_empty
    cage.relations.map { |one| {one.name, one.kind, one.model} }.should eq [{"keeper", "belongs_to", "CqlEditorZoo::Keeper"}]

    models.map(&.name).should contain "HiddenKeeper"
    models.map(&.name).should eq models.map(&.name).sort!
  end

  it "says nothing of models an adapter does not know" do
    provider = Azu::Components::DashboardDataProvider.new(Azu::PerformanceMetrics.new, Time.utc, ::Log.for("spec"))
    adapter = Azu::QueryStore.instance.adapter
    Azu::QueryStore.instance.adapter = nil
    provider.database_models.should be_empty
  ensure
    Azu::QueryStore.instance.adapter = adapter
  end

  it "suggests only methods CQL has" do
    on_model = {{ CqlEditorZoo::Keeper.class.methods.map(&.name.stringify) + CqlEditorZoo::Keeper.class.ancestors.map(&.methods.map(&.name.stringify)).reduce([] of String) { |all, some| all + some } }}
    on_query = {{ ([CQL::ActiveRecord::Queryable::QueryBuilder] + CQL::ActiveRecord::Queryable::QueryBuilder.ancestors).map(&.methods.map(&.name.stringify)).reduce([] of String) { |all, some| all + some } }}
    on_many = {{ ([CQL::ActiveRecord::Relations::Collection] + CQL::ActiveRecord::Relations::Collection.ancestors).map(&.methods.map(&.name.stringify)).reduce([] of String) { |all, some| all + some } }}
    on_record = {{ ([CqlEditorZoo::Keeper] + CqlEditorZoo::Keeper.ancestors.reject(&.name.starts_with?("CQL::ActiveRecord::Model("))).map(&.methods.map(&.name.stringify)).reduce([] of String) { |all, some| all + some } }}
    {"model" => on_model, "query" => on_query, "many" => on_many, "record" => on_record}.each do |kind, known|
      names = suggested(kind)
      names.size.should be > 5
      {kind, names - known}.should eq({kind, [] of String})
    end
  end
end
