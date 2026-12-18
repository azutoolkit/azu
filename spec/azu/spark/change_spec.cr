require "../../spec_helper"
require "../../support/spark_helpers"

module SparkChangeSpec
  # Equal to any record with the same id, whatever else it holds: how an ORM compares saved records.
  class Record
    getter id : Int32
    property title : String

    def initialize(@id : Int32, @title : String)
    end

    def ==(other : Record) : Bool
      id == other.id
    end
  end

  struct Row
    getter id : Int32
    getter title : String

    def initialize(@id : Int32, @title : String)
    end

    def ==(other : Row) : Bool
      id == other.id
    end
  end

  class List < Azu::Spark::Component
    mountable

    state records : Array(Record) = [] of Record
    state rows : Array(Row) = [] of Row
    state current : Record? = nil
    state names : Array(String) = [] of String
    state counts : Hash(String, Int32) = {} of String => Int32
    state page : Int32 = 1

    def mount(socket : Azu::Spark::Socket, params : Azu::Spark::Params) : Nil
      self.records = [Record.new(1, "Old")]
      self.rows = [Row.new(1, "Old")]
      self.current = Record.new(1, "Old")
      self.names = ["a", "b"]
      self.counts = {"a" => 1}
    end

    def render : String
      records.map(&.title).join(",") + "|" + rows.map(&.title).join(",") + "|" + (current.try(&.title) || "")
    end
  end
end

describe Azu::Spark::Change do
  it "renders a reloaded list whose records are equal by key and differ in content" do
    Azu::Spark::Testing.mount(SparkChangeSpec::List) do |view|
      view.component.socket.clear_changes
      view.component.records = [SparkChangeSpec::Record.new(1, "New")]

      view.component.socket.changed.should eq Set{"records"}
      view.component.records.first.title.should eq "New"
    end
  end

  it "does the same for structs and for a single record" do
    Azu::Spark::Testing.mount(SparkChangeSpec::List) do |view|
      view.component.socket.clear_changes
      view.component.rows = [SparkChangeSpec::Row.new(1, "New")]
      view.component.current = SparkChangeSpec::Record.new(1, "New")

      view.component.socket.changed.should eq Set{"rows", "current"}
      view.component.rows.first.title.should eq "New"
      view.component.current.try(&.title).should eq "New"
    end
  end

  it "leaves a state alone when plain values are assigned again" do
    Azu::Spark::Testing.mount(SparkChangeSpec::List) do |view|
      view.component.socket.clear_changes
      view.component.names = ["a", "b"]
      view.component.counts = {"a" => 1}
      view.component.page = 1
      view.component.current = view.component.current
      view.component.records = view.component.records

      view.component.socket.changed?.should be_false
    end
  end

  it "sees a changed element, size or key in plain collections" do
    Azu::Spark::Testing.mount(SparkChangeSpec::List) do |view|
      view.component.socket.clear_changes
      view.component.names = ["a", "c"]
      view.component.counts = {"b" => 1}
      view.component.socket.changed.should eq Set{"names", "counts"}

      view.component.socket.clear_changes
      view.component.names = ["a"]
      view.component.counts = {"b" => 2}
      view.component.current = nil
      view.component.socket.changed.should eq Set{"names", "counts", "current"}
    end
  end

  describe ".unchanged?" do
    it "compares plain values by value" do
      Azu::Spark::Change.unchanged?(1, 1).should be_true
      Azu::Spark::Change.unchanged?("a", "a").should be_true
      Azu::Spark::Change.unchanged?(nil, nil).should be_true
      Azu::Spark::Change.unchanged?(:a, :b).should be_false
      Azu::Spark::Change.unchanged?({1, "a"}, {1, "a"}).should be_true
      Azu::Spark::Change.unchanged?({a: 1}, {a: 2}).should be_false
    end

    it "trusts an object only when it is the same object" do
      record = SparkChangeSpec::Record.new(1, "a")
      Azu::Spark::Change.unchanged?(record, record).should be_true
      Azu::Spark::Change.unchanged?(record, SparkChangeSpec::Record.new(1, "a")).should be_false
      Azu::Spark::Change.unchanged?(SparkChangeSpec::Row.new(1, "a"), SparkChangeSpec::Row.new(1, "a")).should be_false
    end
  end
end
