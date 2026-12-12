require "../../spec_helper"

describe Azu::Helpers::Util do
  describe ".truncate_html" do
    it "keeps the tags it cut inside" do
      Azu::Helpers::Util.truncate_html("<p>Hello <b>World</b></p>", 10)
        .should eq("<p>Hello <b>W...</b></p>")
    end

    it "returns short text unchanged" do
      html = "<p>Hello <b>World</b></p>"
      Azu::Helpers::Util.truncate_html(html, 40).should eq(html)
    end

    it "never closes a void element" do
      Azu::Helpers::Util.truncate_html("<p>Hi<br>there</p>", 6)
        .should eq("<p>Hi<br>...</p>")
    end

    it "never splits an entity" do
      Azu::Helpers::Util.truncate_html("<p>a&amp;bcd</p>", 6)
        .should eq("<p>a&amp;...</p>")
    end

    it "does not count script or style text" do
      html = %(<p>Hello<style>body { color: red }</style> world</p>)
      Azu::Helpers::Util.truncate_html(html, 20).should eq(html)
    end
  end
end
