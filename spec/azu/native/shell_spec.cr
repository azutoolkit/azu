require "../../spec_helper"
require "digest/sha256"

describe "the desktop shell's page script" do
  it "was built from js/azu-native.js (after an edit: `npm run build` in js/)" do
    recorded = File.read("native/shell/page/azu_native.js")[/\A\/\*! azu-native src-sha256:([0-9a-f]{64})/, 1]?
    recorded.should eq Digest::SHA256.hexdigest(File.read("js/azu-native.js"))
  end
end
