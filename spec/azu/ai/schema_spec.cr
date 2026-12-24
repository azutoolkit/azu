require "../../spec_helper"
require "../../../src/azu/ai/ai"

module AISchemaSpec
  enum Team
    Billing
    Support
  end

  struct Item
    include JSON::Serializable
    getter name : String
    getter note : String?
  end

  struct Everything
    include Azu::Request

    @[Azu::Doc("How bad it is")]
    getter severity : Int32
    getter summary : String
    getter team : Team
    getter item : Item
    getter other : Item?
    getter tags : Array(String)
    getter at : Time
    getter code : String
    getter tries : Int32 = 3

    validate severity, gte: 1, lt: 5
    validate summary, presence: true, size: 1..280
    validate tags, size: 0..3
    validate code, match: /^[A-Z]+$/, exclude: ["NONE"]
  end

  struct WithHash
    include Azu::Request
    getter counts : Hash(String, Int32)
  end

  struct WithAny
    include Azu::Request
    getter rows : Array(JSON::Any)
  end

  class Node
    include JSON::Serializable
    getter children : Array(Node)
  end

  struct WithNode
    include Azu::Request
    getter node : Node
  end
end

private def strict(type) : JSON::Any
  JSON.parse(Azu::OpenAPI.encode(Azu::AI::Schema.strict(type)))
end

# Every object of a schema, however deep.
private def objects(value : JSON::Any, found = [] of JSON::Any) : Array(JSON::Any)
  if map = value.as_h?
    found << value if map["type"]? == "object"
    map.each_value { |child| objects(child, found) }
  elsif list = value.as_a?
    list.each { |child| objects(child, found) }
  end
  found
end

describe Azu::AI::Schema do
  it "closes every object and requires every field" do
    all = objects(strict(AISchemaSpec::Everything))
    all.size.should eq 2
    all.each do |object|
      object["additionalProperties"].should eq false
      object["required"].as_a.map(&.as_s).sort!.should eq object["properties"].as_h.keys.sort!
    end
  end

  it "turns the rules a provider refuses into words, and keeps what it knows" do
    schema = strict(AISchemaSpec::Everything)
    fields = schema["properties"]
    fields["severity"].should eq({"type" => "integer", "description" => "How bad it is. Must be: at least 1, less than 5."})
    fields["summary"]["description"].should eq "Must be: not empty, at most 280 characters."
    fields["tags"].should eq({"type" => "array", "items" => {"type" => "string"}, "description" => "Must be: at most 3 items."})
    fields["team"].should eq({"type" => "string", "enum" => ["billing", "support"]})
    fields["at"].should eq({"type" => "string", "format" => "date-time"})
    fields["code"]["description"].should eq %(Must be: matches the pattern ^[A-Z]+$, none of ["NONE"].)
    schema.to_json.should_not match(/minimum|maxLength|"pattern"|int32|maxItems/i)
  end

  it "lets a field that may be left out be null" do
    schema = strict(AISchemaSpec::Everything)
    schema["properties"]["tries"].should eq({"anyOf" => [{"type" => "integer"}, {"type" => "null"}]})
    other = schema["properties"]["other"]["anyOf"].as_a
    other.first.as_h.keys.should eq ["$ref"]
    other.last.should eq({"type" => "null"})
    json = {severity: 1, summary: "s", team: "billing", item: {name: "n", note: nil}, other: nil, tags: [] of String,
            at: "2026-01-01T00:00:00Z", code: "A", tries: nil}.to_json
    value = Azu::Structured.parse(AISchemaSpec::Everything, json).value!
    value.tries.should eq 3
    value.other.should be_nil
  end

  it "refuses by name what an answer cannot be held to" do
    expect_raises(Azu::AI::UnsupportedSchema, /WithHash\.counts is a Hash/) { strict(AISchemaSpec::WithHash) }
    expect_raises(Azu::AI::UnsupportedSchema, /WithAny\.rows\[\] is a value of any type/) { strict(AISchemaSpec::WithAny) }
    expect_raises(Azu::AI::UnsupportedSchema, /Node contains itself/) { strict(AISchemaSpec::WithNode) }
  end

  it "names the contract as a provider accepts it" do
    Azu::AI::Schema.name(AISchemaSpec::Everything).should eq "AISchemaSpec_Everything"
  end
end
