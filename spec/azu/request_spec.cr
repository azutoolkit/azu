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

private def request_validation_compile(source : String) : {Bool, String}
  dir = File.tempname("azu-request-validation")
  Dir.mkdir_p(dir)
  program = File.join(dir, "main.cr")
  library = Path[File.expand_path("../../src/azu", __DIR__)].relative_to(dir).to_s
  library = "./#{library}" unless library.starts_with?('.')
  File.write(program, %(require "#{library}"\n#{source}\n))
  output = IO::Memory.new
  status = Process.run("crystal", ["build", "--no-codegen", "--no-color", program], output: output, error: output)
  {status.success?, output.to_s}
ensure
  FileUtils.rm_rf(dir) if dir
end

describe "Azu::Request validate" do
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
end
