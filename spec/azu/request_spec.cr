require "../spec_helper"

module Azu::RequestSpec
  struct TestRequest
    include Azu::Request

    @name : String
    @age : Int32?
    @active : Bool

    getter name, age, active

    def initialize(@name : String = "", @age : Int32? = nil, @active : Bool = false)
    end
  end

  struct TestSerializableRequest
    include Azu::Request

    @name : String
    @age : Int32?

    getter name, age

    def initialize(@name : String = "", @age : Int32? = nil)
    end
  end

  struct TestQueryRequest
    include Azu::Request

    @name : String

    getter name

    def initialize(@name : String = "")
    end
  end

  struct TestValidationRequest
    include Azu::Request

    @email : String

    getter email

    def initialize(@email : String = "")
    end

    validate email, presence: true, message: "Email is required"
  end
end

describe Azu::Request do
  describe "URI::Params::Serializable integration" do
    it "creates request from URL-encoded form data" do
      form_data = "name=John&age=25&active=true"
      request = Azu::RequestSpec::TestRequest.from_www_form(form_data)

      request.name.should eq "John"
      request.age.should eq 25
      request.active.should eq true
    end

    it "serializes request to URL-encoded form data" do
      request = Azu::RequestSpec::TestSerializableRequest.new(name: "Jane", age: 30)
      form_data = request.to_www_form

      form_data.should contain "name=Jane"
      form_data.should contain "age=30"
    end

    it "maintains compatibility with from_query method" do
      query_string = "name=Test"
      request = Azu::RequestSpec::TestQueryRequest.from_query(query_string)

      request.name.should eq "Test"
    end

    it "works with validation" do
      form_data = "email=test@example.com"
      request = Azu::RequestSpec::TestValidationRequest.from_www_form(form_data)

      request.email.should eq "test@example.com"
      request.valid?.should be_true
    end

    it "handles validation errors" do
      request = Azu::RequestSpec::TestValidationRequest.new
      request.valid?.should be_false
      request.error_messages.should contain "Email is required"
    end
  end
end

# Compiles `source` as a program that loads Azu; `other` becomes a second file of it.
private def request_validation_compile(source : String, other : String = "") : {Bool, String}
  dir = File.tempname("azu-request-validation")
  Dir.mkdir_p(dir)
  program = File.join(dir, "main.cr")
  library = Path[File.expand_path("../../src/azu", __DIR__)].relative_to(dir).to_s
  library = "./#{library}" unless library.starts_with?('.')
  File.write(program, %(require "#{library}"\nrequire "./other"\n#{source}\n))
  File.write(File.join(dir, "other.cr"), other)
  output = IO::Memory.new
  status = Process.run("crystal", ["build", "--no-codegen", "--no-color", program], output: output, error: output)
  {status.success?, output.to_s}
ensure
  FileUtils.rm_rf(dir) if dir
end

module Azu::RequestValidateSpec
  class PersonRequest
    include Azu::Request

    getter age : Int32
    getter name : String

    def initialize(@age = 0, @name = "Ada")
    end

    validate age, gt: 0, lt: 150
    validate name, presence: true
  end

  class BaseRequest
    include Azu::Request

    getter age : Int32

    def initialize(@age = 0)
    end

    validate age, gt: 0
  end

  class AdultRequest < BaseRequest
    validate age, gte: 18
  end

  class SeniorRequest < BaseRequest
    validate age, gte: 65
  end

  class UnchangedRequest < BaseRequest
  end

  # Declares a field, and a rule for it, that the parent does not have.
  class NamedRequest < BaseRequest
    getter name : String

    def initialize(@age = 0, @name = "")
    end

    validate name, presence: true
  end

  # By symbol, for a rule the parent declared by name; and two levels down.
  class RetiredRequest < SeniorRequest
    validate :age, gte: 67
  end

  class RepeatedIncludeRequest < BaseRequest
    include Azu::Request

    validate age, gte: 21
  end

  class Blocked < Schema::Validator
    def initialize(@record : BaseRequest)
    end

    def valid? : Array(Schema::Error)
      [Schema::Error.new(:age, "is blocked")]
    end
  end

  class BlockedRequest < BaseRequest
    use Blocked
  end

  # Overrides the field of a rule its parent has, not the validator its parent uses.
  class BlockedAdultRequest < BlockedRequest
    validate age, gte: 18
  end

  # Adds an error of its own to those of the rules.
  class NotedRequest
    include Azu::Request

    getter age : Int32

    def initialize(@age = 0)
    end

    validate age, gt: 0

    def errors
      previous_def + [Schema::Error.new(:base, "noted")]
    end
  end

  class NotedAdultRequest < NotedRequest
    validate age, gte: 18
  end

  module Limits
    MAX = 150

    class LimitedRequest
      include Azu::Request

      getter age : Int32
      getter name : String

      def initialize(@age = 0, @name = "")
      end

      validate age, lt: MAX
      validate name, presence: true
    end
  end

  # `MAX` is not visible from here: the inherited rule still means `Limits::MAX`.
  class OutsideRequest < Limits::LimitedRequest
    validate name, size: 2..5
  end

  # Declared after its subclass.
  class BaseRequest
    getter? banned : Bool = false

    validate banned?, eq: false
  end

  abstract struct AbstractRequest
    include Azu::Request

    getter page : Int32 = 1

    validate page, gte: 1
  end

  struct ListRequest < AbstractRequest
    validate page, gte: 1, lte: 100
  end
end

describe "Azu::Request validate" do
  it "enforces every rule of the one validate call" do
    [0, 150].each { |age| Azu::RequestValidateSpec::PersonRequest.new(age).valid?.should be_false }
    [1, 149].each { |age| Azu::RequestValidateSpec::PersonRequest.new(age).valid?.should be_true }
  end

  it "keeps the rules of the other fields" do
    Azu::RequestValidateSpec::PersonRequest.new(30, "").errors.map(&.field).should eq [:name]
  end

  it "enforces the rule a subclass declares for a field of its parent" do
    Azu::RequestValidateSpec::AdultRequest.new(17).valid?.should be_false
    Azu::RequestValidateSpec::AdultRequest.new(18).valid?.should be_true
  end

  it "keeps the rule of the parent when a subclass replaces it" do
    [0, 1, 17].map { |age| Azu::RequestValidateSpec::BaseRequest.new(age).valid? }.should eq [false, true, true]
  end

  it "keeps the rules of sibling subclasses apart" do
    Azu::RequestValidateSpec::AdultRequest.new(18).valid?.should be_true
    Azu::RequestValidateSpec::SeniorRequest.new(18).valid?.should be_false
    Azu::RequestValidateSpec::SeniorRequest.new(65).valid?.should be_true
  end

  it "enforces the rules a subclass inherits" do
    Azu::RequestValidateSpec::UnchangedRequest.new(0).valid?.should be_false
    Azu::RequestValidateSpec::UnchangedRequest.new(1).valid?.should be_true
    Azu::RequestValidateSpec::NamedRequest.new(0, "").errors.map(&.field).should eq [:age, :name]
  end

  it "replaces a rule with one that a grandchild declares by symbol" do
    Azu::RequestValidateSpec::RetiredRequest.new(66).errors.map(&.field).should eq [:age]
    Azu::RequestValidateSpec::RetiredRequest.new(67).valid?.should be_true
  end

  it "validates a request held as its parent's type by its own rules" do
    requests = [Azu::RequestValidateSpec::BaseRequest.new(17), Azu::RequestValidateSpec::AdultRequest.new(17)]

    requests.map(&.valid?).should eq [true, false]
  end

  it "accepts a subclass that includes Azu::Request again" do
    Azu::RequestValidateSpec::RepeatedIncludeRequest.from_www_form("age=20").valid?.should be_false
    Azu::RequestValidateSpec::RepeatedIncludeRequest.from_www_form("age=21").valid?.should be_true
  end

  it "keeps a validator a subclass uses to that subclass, and passes it on" do
    Azu::RequestValidateSpec::BaseRequest.new(1).valid?.should be_true
    Azu::RequestValidateSpec::BlockedRequest.new(1).error_messages.should eq ["is blocked"]
    Azu::RequestValidateSpec::BlockedAdultRequest.new(18).error_messages.should eq ["is blocked"]
  end

  it "applies the rules of a subclass whose parent defines errors itself" do
    Azu::RequestValidateSpec::NotedRequest.new(17).errors.map(&.field).should eq [:base]
    Azu::RequestValidateSpec::NotedAdultRequest.new(17).errors.map(&.field).should eq [:age, :base]
  end

  it "finds the constants an inherited rule names where the rule was written" do
    Azu::RequestValidateSpec::OutsideRequest.new(149, "Ada").valid?.should be_true
    Azu::RequestValidateSpec::OutsideRequest.new(150, "A").errors.map(&.field).should eq [:age, :name]
  end

  it "enforces the rules of a subclass of an abstract struct" do
    Azu::RequestValidateSpec::ListRequest.from_www_form("page=100").valid?.should be_true
    Azu::RequestValidateSpec::ListRequest.from_www_form("page=101").valid?.should be_false
  end

  it "rejects a second validate for the same field at compile time" do
    ok, output = request_validation_compile(<<-CR
      struct AgeRequest
        include Azu::Request

        getter age : Int32

        def initialize(@age = 0)
        end

        validate age, gt: 0
        validate age, lt: 150
      end
      CR
    )

    ok.should be_false
    output.should contain "age already has validation rules; put them in one validate call"
  end

  it "allows one validate per field with several rules" do
    ok, output = request_validation_compile(<<-CR
      struct AgeRequest
        include Azu::Request

        getter age : Int32
        getter name : String

        def initialize(@age = 0, @name = "")
        end

        validate age, gt: 0, lt: 150
        validate name, presence: true
      end
      CR
    )

    ok.should be_true, output
  end

  it "lets subclasses declare a rule for a field that a parent or a sibling validates" do
    ok, output = request_validation_compile(<<-CR
      class PersonRequest
        include Azu::Request

        getter age : Int32

        def initialize(@age = 0)
        end

        validate age, gt: 0
      end

      class AdultRequest < PersonRequest
        validate age, gte: 18
      end

      class SeniorRequest < PersonRequest
        validate age, gte: 65
      end
      CR
    )

    ok.should be_true, output
  end

  it "rejects a second validate for the same field in a subclass" do
    ok, output = request_validation_compile(<<-CR
      class PersonRequest
        include Azu::Request

        getter age : Int32

        def initialize(@age = 0)
        end
      end

      class AdultRequest < PersonRequest
        validate age, gte: 18
        validate age, lt: 150
      end
      CR
    )

    ok.should be_false
    output.should contain "age already has validation rules; put them in one validate call"
  end

  {
    "with another field between the calls" => "validate age, gt: 0\nvalidate name, presence: true\nvalidate age, lt: 150",
    "that repeats the same rule"           => "validate age, gt: 0\nvalidate age, gt: 0",
    "that only names the field"            => "validate age, gt: 0\nvalidate age",
    "when both calls name it by symbol"    => "validate :age, gt: 0\nvalidate :age, lt: 150",
    "by symbol after a call by name"       => "validate age, gt: 0\nvalidate :age, lt: 150",
    "by name after a call by symbol"       => "validate :age, gt: 0\nvalidate age, lt: 150",
    "when the type is reopened"            => "validate age, gt: 0\nend\nstruct AgeRequest\nvalidate age, lt: 150",
    "that a mixin already validates"       => "include Aged\nvalidate age, lt: 150",
  }.each do |variant, body|
    it "rejects a second validate #{variant}" do
      ok, output = request_validation_compile(<<-CR
        module Aged
          macro included
            validate age, gt: 0
          end
        end

        struct AgeRequest
          include Azu::Request

          getter age : Int32
          getter name : String

          def initialize(@age = 0, @name = "")
          end

          #{body}
        end
        CR
      )

      ok.should be_false
      output.should contain "Error: age already has validation rules; put them in one validate call"
    end
  end

  it "keeps the fields of different types apart" do
    request = <<-CR
      include Azu::Request
      getter age : Int32

      def initialize(@age = 0)
      end

      validate age, gt: 0
      CR
    ok, output = request_validation_compile(<<-CR, other: "private struct SameName\n#{request}\nend")
      private struct SameName
        #{request}
      end

      module Admin
        struct AgeRequest
          #{request}
        end
      end

      struct AgeRequest
        #{request}
      end

      module Paged
        macro included
          include Azu::Request
          getter page : Int32 = 1
          validate page, gte: 1
        end
      end

      struct UsersRequest
        include Paged
      end

      struct PostsRequest
        include Paged
      end

      class Grandparent
        #{request}
      end

      class Parent < Grandparent
        validate age, gte: 18
      end

      class Child < Parent
        validate age, gte: 21
      end
      CR

    ok.should be_true, output
  end
end
