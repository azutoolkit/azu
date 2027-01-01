require "log/spec"
require "../../spec_helper"
require "../../../src/azu/contract/contract"
require "../../../src/azu/testing/testing"

module ContractDSLSpec
  class Account
    include Azu::Contract

    getter balance : Int32
    @api_token = "tok_live_1"

    expects(:withdraw) { amount > 0 }
    ensures(:withdraw, old: balance) { |result, before| result == before - amount }
    invariant { balance >= 0 }

    expects(:deposit, mode: :log) { amount < 1_000 }

    def initialize(@balance : Int32 = 10)
    end

    def withdraw(amount : Int32) : Int32
      @balance -= amount
    end

    # A second overload: wrapped too, with the same contract.
    def withdraw(amount : Int32, note : String) : Int32
      withdraw(amount)
    end

    def deposit(amount : Int32) : Int32
      @balance += amount
    end

    # A block is passed through to the method.
    expects(:each_unit) { balance > 0 }

    def each_unit(&block : Int32 -> Nil) : Nil
      balance.times { |unit| block.call(unit) }
    end

    expects(:secretly) { amount > 0 }

    private def secretly(amount : Int32) : Int32
      amount
    end

    def through_private(amount : Int32) : Int32
      secretly(amount)
    end
  end

  # A broken `ensures`: what the method returns is not what it promises.
  class Doubler
    include Azu::Contract

    ensures(:double) { |result| result == value * 2 }

    def double(value : Int32) : Int32
      value * 3
    end
  end

  # An argument that counts how often it is inspected.
  class Probe
    property value = 1
    getter inspected = 0

    def inspect(io : IO) : Nil
      @inspected += 1
      io << "probe " << value
    end
  end

  class Inspected
    include Azu::Contract

    expects(:follow) { probe.value > 0 }
    ensures(:follow) { |result| result == 1 }

    # Changes its argument before it breaks its promise.
    def follow(probe : Probe) : Int32
      probe.value += 1
    end

    # One clause follows the mode, the other is always checked.
    expects(:pinned) { probe.value > 0 }
    ensures(:pinned, mode: :check) { |result| result == 1 }

    def pinned(probe : Probe) : Int32
      probe.value += 1
    end
  end

  # The same promises as `Spaced` below, written another way.
  class Compact
    include Azu::Contract

    expects(:run) { x > 0 && x < 10 }

    def run(x : Int32) : Int32
      x
    end
  end

  class Spaced
    include Azu::Contract

    expects(:run) do
      x > 0 &&
        x < 10
    end

    def run(x : Int32) : Int32
      x
    end
  end

  struct TransferRequest
    include Azu::Request

    getter amount : Int32 = 0

    validate amount, gt: 0

    def initialize(@amount : Int32 = 0)
    end
  end

  class AuditedTransferRequest
    include Azu::Request

    getter amount : Int32 = 0

    validate amount, gt: 0
  end

  class LargeTransferRequest < AuditedTransferRequest
    validate amount, gt: 1000
    validate amount, exclude: [1313], message: "is unlucky"
  end

  struct TransferResponse
    include Azu::Response

    def initialize(@amount : Int32)
    end

    def render
      {amount: @amount}.to_json
    end
  end

  # Its contract forbids what the request contract lets through.
  struct TransferEndpoint
    include Azu::Endpoint(TransferRequest, TransferResponse)
    include Azu::Contract

    expects(:call) { transfer_request.amount < 100 }

    def call : TransferResponse
      content_type "application/json"
      TransferResponse.new transfer_request.amount
    end
  end

  struct SignInRequest
    include Azu::Request

    getter email : String
    getter password : String
    getter attempts : Int32 = 0

    def initialize(@email = "", @password = "", @attempts = 0)
    end
  end

  struct SignInEndpoint
    include Azu::Endpoint(SignInRequest, TransferResponse)
    include Azu::Contract

    expects(:call, mode: :log) { sign_in_request.attempts < 2 }
    expects(:call) { sign_in_request.attempts < 3 }

    def call : TransferResponse
      content_type "application/json"
      TransferResponse.new sign_in_request.attempts
    end
  end

  # An object of an app, whose `inspect` holds what it was given.
  class Connection
    def initialize(@headers : Hash(String, Array(String)), @note : String, @api_key : String?, @retries = 3)
    end
  end

  class Caller
    include Azu::Contract

    expects(:send) { connection.nil? }
    expects(:forward) { headers.empty? }
    expects(:read) { request.method == "PUT" }
    expects(:several) { requests.empty? }

    def send(connection : Connection?) : Nil
    end

    def forward(headers : HTTP::Headers) : Nil
    end

    def read(request : HTTP::Request) : Nil
    end

    def several(requests : Array(SignInRequest)) : Nil
    end
  end
end

private def transfer(amount : Int32) : Azu::Testing::Response
  app = Azu::App.new
  app.routes { post "/transfer", ContractDSLSpec::TransferEndpoint }
  Azu::Testing::Client.new(app, [Azu::Handler::Rescuer.new] of HTTP::Handler)
    .post("/transfer", headers: {"Content-Type" => "application/json", "Accept" => "application/json"}, body: {amount: amount}.to_json)
end

# What a sign-in that breaks its contract holds and no log may: every one of these is sent with the request.
private CREDENTIALS = {"s3cr3t-bearer", "s3cr3t-session", "s3cr3t-theme", "s3cr3t-query", "s3cr3t-password", "s3cr3t-key"}

private def sign_in(attempts : Int32, environment : Azu::Environment) : Azu::Testing::Response
  app = Azu::App.new
  app.config.env = environment
  app.config.error_format = Azu::ErrorFormat::Envelope # the format that prints the `details`
  app.routes { post "/sign-in", ContractDSLSpec::SignInEndpoint }
  headers = {
    "Content-Type"  => "application/json",
    "Accept"        => "application/json",
    "Host"          => "localhost",
    "Authorization" => "Bearer s3cr3t-bearer",
    "Cookie"        => "sid=s3cr3t-session; theme=s3cr3t-theme",
    "X-Api-Key"     => "s3cr3t-key",
  }
  Azu::Testing::Client.new(app, [Azu::Handler::Rescuer.new] of HTTP::Handler)
    .post("/sign-in?token=s3cr3t-query", headers: headers,
      body: {email: "ada@example.com", password: "s3cr3t-password", attempts: attempts}.to_json)
end

private def violation(&) : Azu::Contract::Violation
  yield
  fail "expected a contract violation"
rescue violation : Azu::Contract::Violation
  violation
end

private def with_contract_mode(mode : Azu::Contract::Mode, &)
  Azu::Contract.mode = mode
  yield
ensure
  Azu::Contract.mode = nil
end

describe Azu::Contract do
  it "runs the method when its contract holds, every overload of it" do
    account = ContractDSLSpec::Account.new
    account.withdraw(3).should eq 7
    account.withdraw(2, "rent").should eq 5
  end

  it "refuses a call whose expects does not hold, before the method runs" do
    account = ContractDSLSpec::Account.new
    error = violation { account.withdraw(-1) }

    error.contract.should eq "ContractDSLSpec::Account#withdraw expects amount > 0"
    error.status.should eq HTTP::Status::INTERNAL_SERVER_ERROR
    error.code.should eq "contract_violated"
    account.balance.should eq 10
  end

  it "reports the arguments and the instance, with secret-looking names filtered" do
    error = violation { ContractDSLSpec::Account.new.withdraw(-1) }

    error.counterexample["amount"].should eq "-1"
    error.counterexample["@balance"].should eq "10"
    error.counterexample["@api_token"].should eq "[FILTERED]"
  end

  it "checks ensures against the result" do
    error = violation { ContractDSLSpec::Doubler.new.double(2) }

    error.contract.should eq "ContractDSLSpec::Doubler#double ensures result == (value * 2)"
    error.counterexample["result"].should eq "6"
  end

  it "gives ensures the old: snapshot taken before the call" do
    account = ContractDSLSpec::Account.new
    account.withdraw(4).should eq 6
  end

  it "checks the invariant after a method that has a contract" do
    error = violation { ContractDSLSpec::Account.new.withdraw(11) }

    error.contract.should eq "ContractDSLSpec::Account invariant balance >= 0 (after #withdraw)"
  end

  it "passes the block through and keeps a private method private" do
    units = [] of Int32
    account = ContractDSLSpec::Account.new(3)
    account.each_unit { |unit| units << unit }
    units.should eq [0, 1, 2]

    account.through_private(5).should eq 5
    violation { account.through_private(0) }.contract.should contain "#secretly expects"
  end

  it "checks every contract outside the strict environments, whatever the mode" do
    with_contract_mode(Azu::Contract::Mode::Off) do
      violation { ContractDSLSpec::Account.new.withdraw(-1) }
      violation { ContractDSLSpec::Account.new.deposit(5_000) }
    end
  end

  it "follows the mode in a strict environment: off skips, log lets the call go on" do
    with_azu_env(Azu::Environment::Production) do
      with_contract_mode(Azu::Contract::Mode::Off) do
        ContractDSLSpec::Account.new.withdraw(-1).should eq 11
      end
      with_contract_mode(Azu::Contract::Mode::Log) do
        ContractDSLSpec::Account.new.withdraw(-1).should eq 11
      end
      violation { ContractDSLSpec::Account.new.withdraw(-1) }

      # Its own mode: logs, and the call goes on.
      ContractDSLSpec::Account.new.deposit(5_000).should eq 5_010
    end
  end

  it "does not inspect the arguments of a call whose contracts are all off" do
    with_azu_env(Azu::Environment::Production) do
      with_contract_mode(Azu::Contract::Mode::Off) do
        probe = ContractDSLSpec::Probe.new
        ContractDSLSpec::Inspected.new.follow(probe).should eq 2
        probe.inspected.should eq 0
      end
    end
  end

  it "reports the arguments of a contract that is checked while the others are off" do
    with_azu_env(Azu::Environment::Production) do
      with_contract_mode(Azu::Contract::Mode::Off) do
        error = violation { ContractDSLSpec::Inspected.new.pinned(ContractDSLSpec::Probe.new) }
        error.counterexample["probe"].should eq "probe 1"
      end
    end
  end

  it "reports an argument as it was before the call, when the method changed it" do
    error = violation { ContractDSLSpec::Inspected.new.follow(ContractDSLSpec::Probe.new) }
    error.contract.should contain "ensures"
    error.counterexample["probe"].should eq "probe 1"
  end

  it "answers a broken endpoint contract with a 500 problem that names the contract" do
    transfer(5).status_code.should eq 200

    response = with_azu_env(Azu::Environment::Production) { transfer(500) }
    response.status_code.should eq 500
    body = JSON.parse(response.body)
    body["title"].should eq "Contract violated"
    body.to_json.should contain "TransferEndpoint#call expects"
    body["details"]?.should be_nil
    body.to_json.should_not contain "transfer_request.amount ="
  end

  it "shows the counterexample in development only" do
    error = with_azu_env(Azu::Environment::Development) { violation { ContractDSLSpec::Account.new.withdraw(-1) } }
    error.details.try(&.["amount"]?).should eq "-1"

    error = with_azu_env(Azu::Environment::Production) { violation { ContractDSLSpec::Account.new.withdraw(-1) } }
    error.details.should be_nil
  end
end

describe "The counterexample of a broken contract" do
  it "holds no credential of the request, in the log of a raised violation" do
    Log.capture("azu.contract") do |logs|
      response = sign_in(5, Azu::Environment::Production)
      response.status_code.should eq 500

      logs.check(:warn, /SignInEndpoint#call expects/)
      logs.check(:error, /SignInEndpoint#call expects/)
      logged = logs.entry.message
      CREDENTIALS.each { |secret| logged.should_not contain secret }
      logged.should contain "@attempts=5"
      logged.should contain "POST /sign-in"
    end
  end

  it "holds none in the log of a contract that lets the call go on" do
    Log.capture("azu.contract") do |logs|
      response = sign_in(2, Azu::Environment::Production)
      response.status_code.should eq 200

      logs.check(:warn, /SignInEndpoint#call expects/)
      logged = logs.entry.message
      CREDENTIALS.each { |secret| logged.should_not contain secret }
      logged.should contain "@attempts=2"
    end
  end

  it "holds none in the details that development shows" do
    response = sign_in(5, Azu::Environment::Development)
    response.status_code.should eq 500
    response.body.should contain "@attempts=5"
    CREDENTIALS.each { |secret| response.body.should_not contain secret }
  end

  it "takes credentials out of the inspect of any other object" do
    connection = ContractDSLSpec::Connection.new(
      {"Authorization" => ["Bearer s3cr3t-bearer"], "Cookie" => ["sid=s3cr3t-session; theme=s3cr3t-theme", "b=s3cr3t-key"], "Accept" => ["text/html"]},
      "sent with Basic s3cr3t-query", "s3cr3t-password \"quoted\" s3cr3t-key")
    shown = violation { ContractDSLSpec::Caller.new.send(connection) }.counterexample["connection"]

    CREDENTIALS.each { |secret| shown.should_not contain secret }
    shown.should contain "@retries=3"
    shown.should contain "text/html"
  end

  it "names the headers of an HTTP::Headers and the target of an HTTP::Request, and no value" do
    headers = HTTP::Headers{"Authorization" => "Bearer s3cr3t-bearer", "X-Trace" => "s3cr3t-key"}
    shown = violation { ContractDSLSpec::Caller.new.forward(headers) }.counterexample["headers"]
    shown.should contain "X-Trace"
    CREDENTIALS.each { |secret| shown.should_not contain secret }

    request = HTTP::Request.new("POST", "/orders/7?token=s3cr3t-query", headers, "s3cr3t-password")
    shown = violation { ContractDSLSpec::Caller.new.read(request) }.counterexample["request"]
    shown.should contain "POST /orders/7"
    CREDENTIALS.each { |secret| shown.should_not contain secret }
  end

  it "filters the secret fields of each request contract in a list" do
    requests = [ContractDSLSpec::SignInRequest.new("ada@example.com", "s3cr3t-password", 1)]
    shown = violation { ContractDSLSpec::Caller.new.several(requests) }.counterexample["requests"]
    shown.should_not contain "s3cr3t-password"
    shown.should contain "@attempts=1"
  end
end

describe Azu::Contract::Lock do
  it "lists every contract with the hash of its text" do
    entries = Azu::Contract::Lock.entries.to_h { |entry| {entry.symbol, entry} }

    requires = entries["ContractDSLSpec::Account#withdraw expects[0]"]
    requires.kind.should eq "expects"
    requires.text.should eq "amount > 0"
    requires.sha256.should eq Digest::SHA256.hexdigest("amount > 0")

    entries["ContractDSLSpec::Account#withdraw ensures[0]"].text.should eq "result == (before - amount) (old: balance)"
    entries["ContractDSLSpec::Account invariant[0]"].text.should eq "balance >= 0"
    entries["ContractDSLSpec::TransferEndpoint#call expects[0]"].text.should eq "transfer_request.amount < 100"
  end

  it "lists every validate rule and the OpenAPI document" do
    entries = Azu::Contract::Lock.entries.to_h { |entry| {entry.symbol, entry} }

    entries["ContractDSLSpec::TransferRequest.amount"].text.should eq "{gt: 0}"
    entries["ContractDSLSpec::AuditedTransferRequest.amount"].text.should eq "{gt: 0}"
    entries["ContractDSLSpec::LargeTransferRequest.amount"].text.should eq %({exclude: [1313], message: "is unlucky"}, {gt: 1000})
    entries["openapi"].kind.should eq "openapi"
    entries["openapi"].text.should_not contain %("info")
  end

  it "does not change when only spacing and line breaks change" do
    entries = Azu::Contract::Lock.entries.to_h { |entry| {entry.symbol, entry} }

    entries["ContractDSLSpec::Compact#run expects[0]"].sha256.should eq entries["ContractDSLSpec::Spaced#run expects[0]"].sha256
  end

  it "writes a lockfile that reads back, sorted by symbol" do
    document = JSON.parse(Azu::Contract::Lock.to_json)
    document["v"].should eq 1
    symbols = document["entries"].as_a.map(&.["symbol"].as_s)
    symbols.should eq symbols.sort
  end
end
