require "../../spec_helper"

describe Azu::Handler::TrustedHeader do
  it "replaces the value under any spelling of the name, as HTTP::Headers#[]= does" do
    headers = HTTP::Headers{"x_request_id" => "old"}
    Azu::Handler::TrustedHeader.set(headers, Azu::Handler::TrustedHeader.key("X-Request-ID"), "new")

    headers.to_a.should eq [{"x_request_id", ["new"]}]
  end

  # What the helper is for, and the contract for its callers: the value must be valid already. If a Crystal release
  # starts checking here, the shortcut is gone and `HTTP::Headers#[]=` costs the same.
  it "does not check the value again" do
    headers = HTTP::Headers.new
    Azu::Handler::TrustedHeader.set(headers, Azu::Handler::TrustedHeader.key("X-Test"), "unchecked\n")

    headers["X-Test"].should eq "unchecked\n"
  end

  it "yields every header once per value" do
    headers = HTTP::Headers{"Content-Type" => "text/plain"}
    headers.add("Set-Cookie", "a=1")
    headers.add("Set-Cookie", "b=2")
    seen = [] of {String, String}
    Azu::Handler::TrustedHeader.each_value(headers) { |name, value| seen << {name, value} }

    seen.should eq [{"Content-Type", "text/plain"}, {"Set-Cookie", "a=1"}, {"Set-Cookie", "b=2"}]
  end
end

describe "HTTP::Server::Response#write_headers as Azu writes it" do
  it "writes the status line and every header value on a line of its own" do
    io = IO::Memory.new
    response = HTTP::Server::Response.new(io)
    response.status = HTTP::Status::CREATED
    response.headers["X-One"] = "1"
    response.headers.add("X-Many", "a")
    response.headers.add("X-Many", "b")
    response.cookies << HTTP::Cookie.new("session", "abc")
    response.cookies << HTTP::Cookie.new("theme", "dark")
    response.content_type = "text/plain"
    response.print "hello"
    response.close

    io.to_s.should eq "HTTP/1.1 201 Created\r\nX-One: 1\r\nX-Many: a\r\nX-Many: b\r\nContent-Type: text/plain\r\n" \
                      "Content-Length: 5\r\nSet-Cookie: session=abc\r\nSet-Cookie: theme=dark\r\n\r\nhello"
  end

  {% unless flag?(:preview_mt) %}
    it "allocates nothing per header" do
      few = ->(count : Int32) do
        io = IO::Memory.new(4096)
        HotPathHeaders.bytes do
          io.clear
          response = HTTP::Server::Response.new(io)
          count.times { |index| response.headers[HotPathHeaders::NAMES[index]] = "value" }
          response.print "x"
          response.close
        end
      end
      # Setting a header costs about 64 bytes here; the standard library's writer adds an array of 48 for each.
      ((few.call(12) - few.call(2)) / 10).should be < 88
    end
  {% end %}
end

module HotPathHeaders
  NAMES = Array.new(12) { |index| "X-Header-#{index}" }

  def self.bytes(&) : Float64
    50.times { yield }
    before = GC.stats.total_bytes
    500.times { yield }
    (GC.stats.total_bytes - before) / 500
  end
end
