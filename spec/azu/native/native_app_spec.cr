require "../../spec_helper"
require "../../../src/azu/native/native"
require "file_utils"

private struct Peer
  include Azu::Routable

  def call(context : HTTP::Server::Context)
    address = Azu::Handler::ClientAddress.of(context.request)
    context.response << "#{context.request.path} from #{address.inspect}"
    context
  end
end

# An app as the desktop shell starts it: a private folder, the shell's side of the bridge, no network.
private def native(folder_mode = 0o700, & : Azu::App, String, UNIXServer -> _)
  folder = File.tempname("azn")
  Dir.mkdir(folder, folder_mode)
  File.chmod(folder, folder_mode)
  bridge = UNIXServer.new("#{folder}/b")
  ENV["AZU_NATIVE_SOCKET"] = "#{folder}/a"
  ENV["AZU_NATIVE_BRIDGE"] = "#{folder}/b"
  app = Azu::App.new
  app.config.host = "0.0.0.0"
  app.router.get "/peer", Peer.new
  yield app, "#{folder}/a", bridge
ensure
  ENV.delete("AZU_NATIVE_SOCKET")
  ENV.delete("AZU_NATIVE_BRIDGE")
  bridge.try &.close
  FileUtils.rm_rf(folder) if folder
end

private def boot(app : Azu::App, handlers = app.default_handlers) : ::Channel(Exception?)
  finished = ::Channel(Exception?).new(1)
  spawn do
    app.start(handlers, signals: false, teardown: false)
    finished.send(nil)
  rescue error
    finished.send(error)
  end
  finished
end

private def get(socket : String, path : String) : HTTP::Client::Response
  client = HTTP::Client.new(UNIXSocket.new(socket))
  client.get(path, HTTP::Headers{"Host" => "localhost"})
ensure
  client.try &.close
end

private def ended(finished : ::Channel(Exception?)) : Exception?
  select
  when error = finished.receive
    error
  when timeout(5.seconds)
    raise "the app did not stop"
  end
end

describe "an app in the desktop shell" do
  it "is served on its private socket and opens no port" do
    native do |app, socket, bridge|
      finished = boot(app)
      shell = bridge.accept
      get(socket, "/peer").body.should start_with "/peer from"
      File.info(socket).permissions.value.should eq 0o600
      app.address.should be_nil
      app.@server.not_nil!.addresses.map(&.class).should eq [Socket::UNIXAddress]

      app.stop(1.second)
      ended(finished).should be_nil
      File.exists?(socket).should be_false
      shell.close
    end
  end

  it "stops when the shell is gone" do
    native do |app, socket, bridge|
      finished = boot(app)
      shell = bridge.accept
      get(socket, "/peer").status_code.should eq 200
      shell.close
      ended(finished).should be_nil
    end
  end

  it "serves requests that have no client address through the logging, throttling and rescuing handlers" do
    native do |app, socket, bridge|
      handlers = [
        Azu::Handler::RequestId.new, Azu::Handler::Logger.new, Azu::Handler::SimpleLogger.new, Azu::Handler::Rescuer.new,
        Azu::Handler::Throttle.new(interval: 60, duration: 60, threshold: 1, blacklist: [] of String, whitelist: [] of String),
      ] of HTTP::Handler
      finished = boot(app, handlers)
      shell = bridge.accept
      3.times { get(socket, "/peer").status_code.should eq 200 }
      get(socket, "/missing").status_code.should eq 404
      app.stop(1.second)
      ended(finished)
      shell.close
    end
  end

  it "refuses a folder others can open" do
    native(folder_mode: 0o755) do |app, socket, _|
      ended(boot(app)).should be_a Azu::Configuration::BootError
      File.exists?(socket).should be_false
    end
  end

  it "refuses a socket path the system would cut" do
    native do |app, _, _|
      ENV["AZU_NATIVE_SOCKET"] = "/tmp/#{"x" * 100}"
      ended(boot(app)).to_s.should contain "105 bytes long"
    end
  end

  it "leaves nothing behind when the shell cannot be reached" do
    native do |app, socket, bridge|
      bridge.close
      ended(boot(app)).should be_a Socket::ConnectError
      File.exists?(socket).should be_false
    end
  end

  it "changes nothing for a web server" do
    app = Azu::App.new
    app.config.host = "127.0.0.1"
    app.config.port = 0
    app.router.get "/peer", Peer.new
    finished = boot(app)
    wait_until { app.address }.should be_true
    HTTP::Client.get("http://127.0.0.1:#{app.address.not_nil!.port}/peer").status_code.should eq 200
    app.stop(1.second)
    ended(finished).should be_nil
  end
end
