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

    it "returns text that fits exactly unchanged" do
      html = "<p>Hello <b>World</b></p>"
      Azu::Helpers::Util.truncate_html(html, 11).should eq(html)
    end

    it "returns text that fits only without the omission unchanged" do
      Azu::Helpers::Util.truncate_html("abcdefghi", 10).should eq("abcdefghi")
      Azu::Helpers::Util.truncate_html("<p>abcdef</p>", 8).should eq("<p>abcdef</p>")
    end

    it "counts the omission in the length" do
      Azu::Helpers::Util.truncate_html("Hello World", 8).should eq("Hello...")
      Azu::Helpers::Util.truncate_html("Hello World", 8, "…").should eq("Hello W…")
    end

    it "writes only the omission when the length has no room for text" do
      Azu::Helpers::Util.truncate_html("<p>Hello World</p>", 2).should eq("<p>...</p>")
    end

    it "never closes a void element" do
      Azu::Helpers::Util.truncate_html("<p>Hi<br>there</p>", 6)
        .should eq("<p>Hi<br>t...</p>")
      Azu::Helpers::Util.truncate_html(%(<p>Hi<img src="a.png"/>there</p>), 6)
        .should eq(%(<p>Hi<img src="a.png"/>t...</p>))
    end

    it "never splits an entity and counts it as one character" do
      Azu::Helpers::Util.truncate_html("<p>ab&amp;cdef</p>", 6)
        .should eq("<p>ab&amp;...</p>")
      Azu::Helpers::Util.truncate_html("<p>ab&#169;cdef</p>", 6)
        .should eq("<p>ab&#169;...</p>")
      Azu::Helpers::Util.truncate_html("<p>ab&#xA9;cdef</p>", 6)
        .should eq("<p>ab&#xA9;...</p>")
    end

    it "counts a bare ampersand as text" do
      Azu::Helpers::Util.truncate_html("a & b; and more text", 8).should eq("a & b...")
    end

    it "does not count script or style text" do
      html = %(<p>Hello<style>body { color: red }</style> world</p>)
      Azu::Helpers::Util.truncate_html(html, 20).should eq(html)
    end

    it "never cuts inside script or style text" do
      Azu::Helpers::Util.truncate_html("<script>if (a < b) { go() }</script><p>Hello world</p>", 8)
        .should eq("<script>if (a < b) { go() }</script><p>Hello...</p>")
    end

    it "finds the end of a script or style element whatever the case of its closing tag" do
      Azu::Helpers::Util.truncate_html("<STYLE>p{color:red}</STYLE><p>Hello world</p>", 8)
        .should eq("<STYLE>p{color:red}</STYLE><p>Hello...</p>")
    end

    it "does not end a tag at a > inside a quoted attribute" do
      Azu::Helpers::Util.truncate_html(%(<p title="a > very long title">Hello world</p>), 8)
        .should eq(%(<p title="a > very long title">Hello...</p>))
      Azu::Helpers::Util.truncate_html(%(<p title='a > "b"'>Hello world</p>), 8)
        .should eq(%(<p title='a > "b"'>Hello...</p>))
    end

    it "keeps a comment whole and does not count it" do
      Azu::Helpers::Util.truncate_html("<p>Hello<!-- a > b, not text --> world</p>", 8)
        .should eq("<p>Hello...</p>")
      html = "<p>Hi<!-- a long comment that is not text --></p>"
      Azu::Helpers::Util.truncate_html(html, 5).should eq(html)
    end

    it "closes the open elements in reverse" do
      Azu::Helpers::Util.truncate_html("<div><ul><li><a href='/x'>Hello world</a></li></ul></div>", 8)
        .should eq("<div><ul><li><a href='/x'>Hello...</a></li></ul></div>")
    end

    it "does not close an element that was closed before the cut" do
      Azu::Helpers::Util.truncate_html("<p><b>Hi</b> there, world</p>", 8)
        .should eq("<p><b>Hi</b> th...</p>")
    end

    it "puts the omission where the text stops, not after the tags that follow" do
      Azu::Helpers::Util.truncate_html("<p>Hello</p><p>world, again</p>", 8)
        .should eq("<p>Hello...</p>")
    end

    it "counts characters, not bytes" do
      Azu::Helpers::Util.truncate_html("<p>ñandú çedilla</p>", 8).should eq("<p>ñandú...</p>")
    end

    it "reads a < that starts no tag as text" do
      Azu::Helpers::Util.truncate_html("1 < 2 and 3 > 2, always", 8).should eq("1 < 2...")
    end

    it "returns markup that never ends unchanged instead of raising" do
      ["<p>Hello world <b", "<p>Hello world<!-- never closed", "<script>never closed, long text",
       %(<p title="never closed>Hello world</p>)].each do |html|
        Azu::Helpers::Util.truncate_html(html, 8).should eq(html)
      end
    end

    it "writes the omission as given, or escaped when asked" do
      Azu::Helpers::Util.truncate_html("<p>Hello world</p>", 8, "<i>")
        .should eq("<p>Hello<i></p>")
      Azu::Helpers::Util.truncate_html("<p>Hello world</p>", 8, "<i>", escape_omission: true)
        .should eq("<p>Hello&lt;i&gt;</p>")
    end
  end
end
