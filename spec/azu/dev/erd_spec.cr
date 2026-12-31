require "../../spec_helper"
require "sqlite3"
require "../../../src/azu/cql"
require "../../../src/azu/dev/dev"
require "../../support/integration_helpers"

include IntegrationHelpers

private alias ERD = Azu::Dev::ERD
private alias Table = Azu::DatabaseAdapter::Table
private alias Column = Azu::DatabaseAdapter::Column
private alias Reference = Azu::DatabaseAdapter::Reference

ErdSpecDB = Azu::CQL.schema(:erd_spec, "sqlite3://%3Amemory%3A") do
  table :users do
    primary :id, Int64
    column :email, String, unique: true
    column :handle, String
    column :name, String
    index [:handle], unique: true
    index [:name, :email], unique: true
  end
  table :profiles do
    primary :id, Int64
    column :user_id, Int64, unique: true
    foreign_key :user_id, references: :users
  end
  table :comments do
    primary :id, Int64
    column :user_id, Int64, null: true
    column :parent_id, Int64, null: true
    foreign_key :user_id, references: :users
    foreign_key :parent_id, references: :comments
  end
end

# Declaring a schema gives it to the dashboard, where the specs of the other files expect no database.
Azu::QueryStore.instance.adapter = nil

private def tables : Array(Table)
  Azu::CQL::SchemaAdapter.new(ErdSpecDB).tables.not_nil!
end

private def column(name : String, primary = false, null = false) : Column
  Column.new(name, "Int64", null, primary)
end

private def table(name : String, columns : Array(Column), key : Reference? = nil) : Table
  Table.new(name, columns, key ? [key] : [] of Reference)
end

private def page(tables : Array(Table)) : String
  adapter = ErdSpecAdapter.new(tables)
  before = Azu::QueryStore.instance.adapter
  Azu::QueryStore.instance.adapter = adapter
  Azu::Components::DevDashboardComponent.new(metrics: Azu::PerformanceMetrics.new).render
ensure
  Azu::QueryStore.instance.adapter = before
end

private class ErdSpecAdapter < Azu::CQL::SchemaAdapter
  def initialize(@declared : Array(Table))
    super(ErdSpecDB)
  end

  def tables : Array(Table)?
    @declared
  end
end

describe ERD do
  it "knows a column that is unique by itself from one that is so with others" do
    users = tables.find!(&.name.==("users"))
    users.columns.map { |one| {one.name, one.unique} }.should eq [{"id", true}, {"email", true}, {"handle", true}, {"name", false}]
  end

  it "says of each foreign key whether it is of many rows, and whether it may be empty" do
    ERD.new(tables).lines.map(&.to_s).sort!.should eq [
      "comments.parent_id refers to comments.id: many to one, optional",
      "comments.user_id refers to users.id: many to one, optional",
      "profiles.user_id refers to users.id: one to one",
    ]
    ERD.new(tables).neighbours("users").should eq %w[comments profiles]
    ERD.new(tables).neighbours("comments").should eq %w[users]
  end

  it "takes a key of two columns as one line, single when it is the whole primary key" do
    target = table("orders", [column("shop_id", primary: true), column("number", primary: true)])
    key = Reference.new(%w[shop_id number], "orders", %w[shop_id number])
    lines = ERD.new([target, table("invoices", [column("shop_id", primary: true), column("number", primary: true)], key),
                     table("items", [column("id", primary: true), column("shop_id"), column("number")], key),
                     table("lines", [column("shop_id", primary: true), column("number", primary: true), column("line", primary: true)], key)]).lines
    lines.map { |line| {line.from, line.many} }.should eq [{"invoices", false}, {"items", true}, {"lines", true}]
  end

  it "draws a table that is referred to and not declared" do
    box = ERD.new([table("posts", [column("author_id")], Reference.new(["author_id"], "authors", ["id"]))]).boxes.first
    {box.name, box.declared, box.columns.size}.should eq({"authors", false, 0})
  end

  it "folds the columns of a tall table, never one that a line ends at" do
    columns = [column("id", primary: true)] + Array.new(20) { |i| column("c#{i}") } + [column("code"), column("user_id")]
    erd = ERD.new([table("wide", columns, Reference.new(["user_id"], "users", ["id"])), table("small", [column("wide_code")], Reference.new(["wide_code"], "wide", ["code"]))])
    folded = erd.boxes.find!(&.name.==("wide")).folded
    folded.size.should eq columns.size - ERD::SHOWN_COLUMNS
    folded.should_not contain "id"
    folded.should_not contain "code"
    folded.should_not contain "user_id"
    erd.boxes.find!(&.name.==("small")).folded.should be_empty
  end

  it "keeps the best connected tables of a large database, and says how many it leaves out" do
    many = Array.new(ERD::MAX_BOXES + 10) { |i| table("a#{i.to_s.rjust(3, '0')}", [column("id")]) }
    erd = ERD.new(many + [table("zoo", [column("id")]), table("zebras", [column("zoo_id")], Reference.new(["zoo_id"], "zoo", ["id"]))])
    erd.boxes.size.should eq ERD::MAX_BOXES
    erd.omitted.should eq 12
    erd.boxes.last(2).map(&.name).should eq %w[zebras zoo]
    erd.lines.size.should eq 1
  end
end

describe "the Data part of the Catalog tab" do
  it "holds the diagram's tables and lines, and the list, open for a page without the script" do
    html = page(tables)
    html.should contain "aria-label='users: 4 columns, related to comments, profiles'"
    html.should match(/<details class='azd-map-list' id='azd-erd-list' open/)
    html.should match(/<div id='azd-erd' class='azd-erd' hidden/)
    html.should contain "3 tables, 3 relations"
  end

  it "keeps hostile names inside their attributes" do
    name = %(x' onload='alert(1)"><img src=x>)
    html = page([table(name, [column(name)], Reference.new([name], name, [name]))])
    html.should_not contain "<img src=x>"
    html.should_not contain "x' onload='"
  end
end
