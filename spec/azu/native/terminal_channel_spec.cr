require "../../spec_helper"
require "../../../src/azu/native/testing"
require "http/server"

private class SpecTerminals < Azu::Native::TerminalChannel
  class_property script = ""
  class_getter last : Azu::Native::Terminal?

  def start(columns : Int32, rows : Int32) : Azu::Native::Terminal
    @@last = Azu::Native::Terminal.new("/bin/sh", ["-c", self.class.script], columns: columns, rows: rows)
  end
end

# A page connected to a terminal that runs *script*.
private class Page
  getter output = IO::Memory.new
  getter told = ::Channel(JSON::Any).new(16)
  getter closed = ::Channel(HTTP::WebSocket::CloseCode).new(1)
  property? acknowledges = true

  def initialize(address : Socket::IPAddress, query = "")
    @socket = HTTP::WebSocket.new("127.0.0.1", "/terminal#{query}", address.port)
    @socket.on_binary { |bytes| @output.write(bytes); send({ack: 1}) if acknowledges? }
    @socket.on_message { |text| @told.send(JSON.parse(text)) }
    @socket.on_close { |code, _| @closed.send(code) }
    spawn { @socket.run rescue nil }
  end

  def send(message) : Nil
    @socket.send(message.to_json)
  end

  def type(text : String) : Nil
    @socket.send(text.to_slice)
  end

  def leave : Nil
    @socket.close
  end

  def wait_for(text : String) : Nil
    200.times { return if @output.to_s.includes?(text); sleep 25.milliseconds }
    fail "the page got #{@output.to_s.inspect}, without #{text.inspect}"
  end

  def told! : JSON::Any
    select
    when message = @told.receive
      message
    when timeout(5.seconds)
      fail "the page was told nothing"
    end
  end
end

private def terminal(script : String, query = "", & : Page ->) : Nil
  SpecTerminals.script = script
  router = Azu::Router.new
  router.ws("/terminal", SpecTerminals)
  server = HTTP::Server.new { |context| router.process(context) }
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  page = Page.new(address, query)
  yield page
ensure
  page.try &.leave
  server.try &.close
end

describe Azu::Native::TerminalChannel do
  it "shows a program, passes typing on and says how it ended" do
    Azu::Native.fake do
      terminal("stty size; read line; echo got $line; exit 4", "?columns=90&rows=20") do |page|
        page.wait_for("20 90")
        page.type("hello\r")
        page.wait_for("got hello")
        page.told!.should eq({"exit" => 4, "signal" => nil})
        page.closed.receive.normal_closure?.should be_true
      end
    end
  end

  it "resizes, and ignores what means nothing" do
    Azu::Native.fake do
      terminal("trap 'stty size' WINCH; echo up; while :; do sleep 0.05; done") do |page|
        page.wait_for("up")
        page.send({resize: [0, -1]})
        page.send("what")
        page.send({resize: [70, 15]})
        page.wait_for("15 70")
      end
    end
  end

  it "stops reading a program whose page draws too slowly, and goes on when the page has caught up" do
    Azu::Native.fake do
      terminal("yes", "") do |page|
        page.acknowledges = false
        page.wait_for("y")
        size = 0
        20.times do
          sleep 50.milliseconds
          break if size == page.output.size && size > 0
          size = page.output.size
        end
        sleep 200.milliseconds
        page.output.size.should eq size
        size.should be <= (Azu::Native::TerminalChannel::WINDOW + 1) * 80 * 1024

        # Ctrl-C arrives although the output is held up
        page.type("\u{3}")
        page.acknowledges = true
        page.send({ack: 16})
        page.told!["signal"].should eq "INT"
      end
    end
  end

  it "keeps many small messages of a fast program in order" do
    Azu::Native.fake do
      terminal("i=0; while [ $i -lt 3000 ]; do echo line$i; i=$((i+1)); done") do |page|
        page.told!["exit"].should eq 0
        page.output.to_s.lines.should eq Array.new(3000) { |number| "line#{number}" }
      end
    end
  end

  it "shows all a program printed, also when it ended long before the page has drawn it" do
    Azu::Native.fake do
      terminal("head -c 3000000 /dev/zero | tr '\\0' x; echo LAST") do |page|
        page.acknowledges = false
        sleep 1.second
        page.output.size.should be < 3_000_000
        page.acknowledges = true
        page.send({ack: Azu::Native::TerminalChannel::WINDOW})
        page.wait_for("LAST")
        page.output.size.should eq 3_000_006
        page.told!["exit"].should eq 0
      end
    end
  end

  it "ends the program when the page is left" do
    Azu::Native.fake do
      terminal("echo up; sleep 1000") do |page|
        page.wait_for("up")
        page.leave
        status = ::Channel(Process::Status).new(1)
        spawn { status.send(SpecTerminals.last.not_nil!.wait) }
        select
        when ended = status.receive
          ended.exit_signal?.should eq Signal::HUP
        when timeout(5.seconds)
          fail "the program still runs"
        end
      end
    end
  end

  it "refuses a page outside the desktop shell, and says so" do
    terminal("echo never") do |page|
      page.told!["error"].as_s.should contain "desktop shell"
      page.closed.receive.policy_violation?.should be_true
      page.output.size.should eq 0
    end
  end
end
