require "../../spec_helper"
require "../../../src/azu/testing/testing"
require "../../../src/azu/storage/storage"

describe "azu_storage.js" do
  it "is the script built from js/azu-storage.js (recorded source hash matches)" do
    source = File.read(File.join(__DIR__, "../../../js/azu-storage.js"))
    Azu::Storage::CLIENT_SOURCE[/\A\/\*! azu-storage src-sha256:([0-9a-f]{64})/, 1]?.should eq(Digest::SHA256.hexdigest(source)),
      "js/azu-storage.js changed without rebuilding the script: run `npm install && npm run build` in js/ and commit the result"
  end

  it "is served where the files are, and only sent again when it changed" do
    app = Azu::App.new
    app.config.storage = Azu::Storage::Configuration.new
    app.routes { mount Azu::Storage.app(app.config), at: "/files" }
    client = Azu::Testing::Client.new(app)
    response = client.get("/files/azu_storage.js")
    {response.status_code, response.body, response.headers["Content-Type"], response.headers["Cache-Control"]}
      .should eq({200, Azu::Storage::CLIENT_SOURCE, "application/javascript; charset=utf-8", "no-cache"})
    client.get("/files/azu_storage.js", headers: {"If-None-Match" => response.headers["ETag"]}).status_code.should eq(304)
  end
end
