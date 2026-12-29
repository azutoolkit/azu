require "../../spec_helper"
require "http/client"
require "sqlite3"
require "../../../src/azu/cql"

# `Azu::CQL::Middleware` in front of a real server: what a slow client, a missing record and a duplicate do.
module RequestTransactionSpec
  DB_FILE = File.tempname("azu_cql_request_transaction", ".db")

  # One connection: a request that holds it stops every other
  SCHEMA = begin
    schema = Azu::CQL.schema(:request_transaction, "sqlite3://#{DB_FILE}?max_pool_size=1&checkout_timeout=0.2&busy_timeout=5000") do
      table :notes do
        primary :id, Int64
        text :title
        index :title, unique: true
      end
    end
    schema.build
    schema
  end

  class Note
    include CQL::ActiveRecord::Model(Int64)
    db_context SCHEMA, :notes

    property id : Int64?
    property title : String

    def initialize(@title : String)
    end
  end

  struct Input
    include Azu::Request

    getter title : String = ""
  end

  struct Text
    include Azu::Response

    def initialize(@text : String)
    end

    def render : String
      @text
    end
  end

  struct Create
    include Azu::Endpoint(Input, Text)

    post "/notes"

    def call : Text
      Note.create!(title: input.title[0, 20])
      Text.new(input.title.size.to_s)
    end
  end

  struct Show
    include Azu::Endpoint(Input, Text)

    get "/notes/:id"

    def call : Text
      Text.new(Note.find!(params["id"].to_i64).title)
    end
  end

  struct Export
    include Azu::Endpoint(Input, Azu::Response::Stream)

    post "/export"

    def call : Azu::Response::Stream
      Azu::Response::Stream.new do |sink|
        Note.create!(title: "exported")
        sink << "one row"
        raise "the second row is broken"
      end
    end
  end

  def self.serve(&) : Nil
    app = Azu::App.new
    app.routes do
      endpoint Create
      endpoint Show
      endpoint Export
    end
    handlers = [Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new, Azu::CQL::Middleware.new(SCHEMA, transaction: true)] of HTTP::Handler
    server = app.server(handlers)
    address = server.bind_unused_port("127.0.0.1")
    spawn { server.listen }
    Fiber.yield
    begin
      yield address
    ensure
      server.close
    end
  end

  def self.titles : Array(String)
    SCHEMA.query.from(:notes).select(:title).all(String)
  end
end

describe "Azu::CQL::Middleware transaction: true" do
  before_each { RequestTransactionSpec::SCHEMA.exec("DELETE FROM notes") }

  it "holds no connection while a client is still sending its body" do
    RequestTransactionSpec.serve do |address|
      note = RequestTransactionSpec::Note.create!(title: "first")
      slow = TCPSocket.new(address.address, address.port)
      slow << "POST /notes HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 11\r\n\r\ntitle="
      slow.flush
      sleep 50.milliseconds

      HTTP::Client.get("http://#{address}/notes/#{note.id}").body.should eq "first"

      slow << "later"
      slow.flush
      HTTP::Client::Response.from_io(slow).body.should eq "5"
      RequestTransactionSpec.titles.sort!.should eq ["first", "later"]
    ensure
      slow.try(&.close)
    end
  end

  it "passes a body on whole when it does not fit in memory" do
    size = Azu::CQL::ReceivedBody::MEMORY.to_i + 100_000
    RequestTransactionSpec.serve do |address|
      HTTP::Client.post("http://#{address}/notes", form: "title=#{"x" * size}").body.should eq size.to_s
    end
  end

  it "answers 413 for a body over the limit" do
    size = Azu.current_config.upload.max_file_size + 1
    RequestTransactionSpec.serve do |address|
      HTTP::Client.post("http://#{address}/notes", form: "title=#{"x" * size}").status_code.should eq 413
    end
  end

  it "answers 404 for a record find! does not find, without the query" do
    RequestTransactionSpec.serve do |address|
      response = HTTP::Client.get("http://#{address}/notes/404404")
      response.status_code.should eq 404
      response.body.should_not contain "No records"
    end
  end

  it "answers 409 for a value a unique index already holds, without naming it" do
    RequestTransactionSpec.serve do |address|
      HTTP::Client.post("http://#{address}/notes", form: "title=same").status_code.should eq 200
      response = HTTP::Client.post("http://#{address}/notes", form: "title=same")
      response.status_code.should eq 409
      response.body.should_not contain "notes"
      RequestTransactionSpec.titles.should eq ["same"]
    end
  end

  it "rolls back the writes of a stream that fails after its headers are out" do
    RequestTransactionSpec.serve do |address|
      expect_raises(IO::Error) { HTTP::Client.post("http://#{address}/export").body }
      RequestTransactionSpec.titles.should be_empty
    end
  end
end

describe Azu::CQL::ReceivedBody do
  it "reads one byte over hygiene.max_body_size at most" do
    config = Azu.current_config
    config.hygiene.max_body_size = 10_u64
    source = IO::Memory.new("0123456789abcdef")
    Azu::CQL::ReceivedBody.read(source) do |body|
      source.pos.should eq 11
      body.gets_to_end.should eq "0123456789abcdef"
    end
  ensure
    config.hygiene.max_body_size = nil if config
  end

  it "reads no more than the parameters may take, and hands over the rest" do
    config = Azu.current_config
    limits = {config.upload.max_request_size, config.upload.max_file_size}
    config.upload.max_request_size = config.upload.max_file_size = 2_000_000_u64
    text = "0123456789" * 300_000
    source = IO::Memory.new(text)

    Azu::CQL::ReceivedBody.read(source) do |body|
      source.pos.should eq 2_000_001
      body.gets_to_end.should eq text
    end
  ensure
    config.upload.max_request_size, config.upload.max_file_size = limits if config && limits
  end
end
