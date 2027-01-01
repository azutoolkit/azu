require "../../spec_helper"
require "../../../src/azu/contract/contract"

module ShownSpec
  # An object of an app that writes an `inspect` of its own.
  record Raw, text : String do
    def inspect(io : IO) : Nil
      io << text
    end
  end

  class Broken
    def inspect(io : IO) : Nil
      raise "no"
    end
  end

  class Typed
    def initialize(@mark : Char, @password : String | Char | Regex, @id = 1)
    end
  end

  abstract struct Form
    include Azu::Request
  end

  struct LoginForm < Form
    getter email : String = "ada@example.com"
    getter password : String = "hunter2"

    def initialize
    end
  end

  class Holder
    def initialize(@request : HTTP::Request, @id = 1)
    end
  end

  class Tree
    getter children = [] of Tree
  end
end

private def shown(value) : String
  Azu::Contract.describe("value", value)
end

private def filter(text : String) : String
  Azu::Contract::Inspected.filter(text)
end

describe Azu::Contract::Inspected do
  it "leaves a text without secrets as it is" do
    [
      %(#<Cart:0x7f01 @items=[#<Item:0x7f02 @name="Tea, \\"green\\"", @price=3>], @paid=false>),
      %({"a" => 1, :b => nil, "c, d" => [1, 2]}), "nil", "", %("unclosed), "ünïcode ✓", "1 => 2 > 1",
    ].each { |text| filter(text).should eq text }
  end

  it "replaces the whole value behind a secret-looking name, however deep it goes" do
    {
      %(#<User:0x7f01 @id=1, @password="a, \\"b\\" c", @name="Ada">) => %(#<User:0x7f01 @id=1, @password=[FILTERED], @name="Ada">),
      %({password: "x", id: 1})                                      => %({password: [FILTERED], id: 1}),
      %({"Cookie" => ["a=1; b=2", "c=3"], "Accept" => ["*/*"]})      => %({"Cookie" => [FILTERED], "Accept" => ["*/*"]}),
      %({:api_key => "x", :id => 1})                                 => %({:api_key => [FILTERED], :id => 1}),
      %(@session=#<S:0x7f01 @data={"u" => "x > y"}, @n=1>, @id=1)    => %(@session=[FILTERED], @id=1),
      %(@credentials=App::Creds(@user="ada", @word="x"), @id=1)      => %(@credentials=[FILTERED], @id=1),
      %(@token="never closed, @id=1)                                 => %(@token=[FILTERED]),
      %({"api_key" => "x", "otp" => "1", "x" => 2})                  => %({"api_key" => [FILTERED], "otp" => [FILTERED], "x" => 2}),
      %({"X-Api-Key" => ["x"], "session" => "y", "pin" => "z"})      => %({"X-Api-Key" => [FILTERED], "session" => [FILTERED], "pin" => [FILTERED]}),
    }.each { |text, expected| filter(text).should eq expected }
  end

  it "takes a header, a pair and an address out of a string" do
    [
      "GET / HTTP/1.1\r\nAuthorization: Bearer hunter2\r\nAccept: */*",
      "Cookie: theme=hunter2; lang=hunter2",
      %({"password":"hunter2 hunter2","id":1}), "password=hunter2&id=1", "password: 'hunter2 hunter2'",
      "postgres://app:hunter2@db/shop", "https://example.com/?token=hunter2",
    ].each do |text|
      shown = filter(text.inspect)
      shown.should_not contain "hunter2"
      shown.should contain "[FILTERED]"
    end
    filter("GET / HTTP/1.1\r\nCookie: a=1; b=2\r\nAccept: */*".inspect).should contain "Accept: */*"
  end

  it "follows a quote in a character or a pattern" do
    ['"', '\'', '\\', '\n', '\u0001'].each do |mark|
      {"hunter2, hunter2", '"', /a,hunter2"/}.each do |password|
        text = shown(ShownSpec::Typed.new(mark, password))
        text.should_not contain "hunter2"
        text.should contain "@password=[FILTERED], @id=1"
      end
    end
    filter(%(@a=/"/, @password="hunter2", @id=1)).should_not contain "hunter2"
  end

  it "takes credentials out of a string with a harmless name" do
    [
      %(#<Foo @q="token=hunter2", @id=1>), %({"note" => "password=hunter2", "id" => 1}), %(@query="a=1&token=hunter2&y=1", @id=1),
      %(@body=#{%({"access_token":"hunter2","b":{"password":"hunter2"}}).inspect}, @id=1),
      %(@pattern=/"/, @token=#<Foo @a=hunter2, @b=hunter2>, @id=1),
    ].each do |text|
      filter(text).should_not contain "hunter2"
      filter(text).should match /id"?(=| => )1/
    end
  end

  it "takes credentials out of a text without quotes" do
    shown(Exception.new(%(Authorization: Digest username="bob", response="hunter2"))).should_not contain "hunter2"
    ["postgres://app:hunter2@db/shop", "bad header Bearer hunter2", "Cookie: a=hunter2; b=hunter2", "password=hunter2"].each do |text|
      shown(ShownSpec::Raw.new(text)).should_not contain "hunter2"
      shown(Exception.new(text)).should_not contain "hunter2"
    end
  end
end

describe Azu::Contract::Shown do
  it "filters collections by their keys, and shows a request in them by its path" do
    shown({"api_key" => "hunter2", "pass" => "hunter2", "id" => "1"}).should eq %({"api_key" => [FILTERED], "pass" => [FILTERED], "id" => "1"})
    shown({pin: "hunter2", id: 1}).should eq "{pin: [FILTERED], id: 1}"
    shown(JSON.parse(%({"api_key": "hunter2", "card": "hunter2", "id": 1}))).should eq %(JSON::Any({"api_key" => [FILTERED], "card" => [FILTERED], "id" => 1}))

    request = HTTP::Request.new("GET", "/reset/hunter2hunter2?a=hunter2", HTTP::Headers{"X-Trace" => "hunter2"})
    [shown({"r" => request}), shown({request, 1}), shown({r: request}), shown(Set{request}), shown(Deque{request}),
     shown([[request]]), shown({1, request.headers})].each do |text|
      text.should_not contain "hunter2"
      text.should contain "X-Trace" unless text.includes?("GET /reset/[value]")
    end
  end

  it "keeps the target and the headers of a request that another object holds" do
    request = HTTP::Request.new("GET", "/reset/hunter2hunter2?a=hunter2", HTTP::Headers{"Cookie" => "a=hunter2"})
    [shown(ShownSpec::Holder.new(request)), shown(Slice[request]), shown([request].each)].each { |text| text.should_not contain "hunter2" }
    shown(ShownSpec::Holder.new(request)).should contain %(@resource="/reset/[value]")
  end

  it "shows a value by the type it has, where a variable only names its parent" do
    form = ShownSpec::LoginForm.new.as(ShownSpec::Form)
    [shown(form), shown([form]), shown(form.as(Azu::Request))].each do |text|
      text.should contain "ada@example.com"
      text.should_not contain "hunter2"
    end
  end

  it "takes any text of a client, however long, and never raises" do
    ["Cookie: ", "Authorization: ", %(password: "), "a@b://", "x" * 40, %(\\"), "[", "'", "/"].each do |start|
      [start + "a" * 1_000_000, start * 100_000].each do |text|
        shown(text).size.should be <= Azu::Contract::Shown::SIZE + 10
      end
    end
    shown(String.new(Bytes[0x61, 0xff])).should contain "a"
    shown(ShownSpec::Raw.new(String.new(Bytes[0x61, 0xff]))).should contain "a"
    shown(ShownSpec::Broken.new).should eq "[not shown]"
    shown(Exception.new("a\nERROR - forged")).should_not contain "\n"
  end

  it "keeps the password of an address that the cut goes through" do
    size = Azu::Contract::Shown::SIZE
    (size - 30..size).each { |at| shown("x" * (at - 20) + " postgres://app:hunter2hunter2@db").should_not contain "hunter" }
  end

  it "shows the first entries of a long list, and ends in one that holds itself" do
    shown((1..30).map { |n| {n, "a"} }).should end_with %({20, "a"}, ... 10 more])
    shown((1..30).to_a).should end_with "29, 30]"
    tree = ShownSpec::Tree.new
    tree.children << tree
    shown(tree).should contain "Tree"
    shown({1 => {2 => {3 => {4 => {5 => {request: 1}}}}}}).should contain "..."
  end
end
