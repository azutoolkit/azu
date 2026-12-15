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

    it "reads markup that never ends as a browser does: it is not text, and nothing raises" do
      Azu::Helpers::Util.truncate_html("<p>Hello world <b", 8).should eq("<p>Hello...</p>")
      Azu::Helpers::Util.truncate_html("<p>Hello world<!-- never closed", 8).should eq("<p>Hello...</p>")
      Azu::Helpers::Util.truncate_html("Hello world<script>never closed", 8).should eq("Hello...")
      # the text of an unfinished tag cannot be used to get around the length
      Azu::Helpers::Util.truncate_html("Hello world, long text <a", 8).should eq("Hello...")
      ["<p>Hi <b", "<p>Hi<!-- never closed", "<script>never closed, long text"].each do |html|
        Azu::Helpers::Util.truncate_html(html, 8).should eq(html)
      end
    end

    it "does not raise on fragments of markup, whatever the length" do
      ["", "<", "</", "<!", "<?", "<>", "</>", "<a", "&", "&#;", "&#x;", "a<", "a&", "<!--", "<![CDATA["].each do |html|
        [-5, 0, 1, 8].each do |length|
          Azu::Helpers::Util.truncate_html(html, length)
          Azu::Helpers::Util.truncate_html(html + " and some more text", length)
        end
      end
    end

    it "writes the whole omission when the length is shorter than it" do
      Azu::Helpers::Util.truncate_html("abcdef", 2).should eq("...")
      Azu::Helpers::Util.truncate_html("abcdef", 0).should eq("...")
      Azu::Helpers::Util.truncate_html("abcdef", -5).should eq("...")
    end

    it "reads /> as closing only a void element, as a browser does" do
      Azu::Helpers::Util.truncate_html("<a href=/users/>Hello world long text</a> after", 8)
        .should eq("<a href=/users/>Hello...</a>")
      Azu::Helpers::Util.truncate_html("<div/>Hello world long text</div> after", 8)
        .should eq("<div/>Hello...</div>")
    end

    it "never writes the omission inside a script or style written with />" do
      html = "<script/>var a=1; var b=2; var c=3;</script>"
      Azu::Helpers::Util.truncate_html(html, 12, ";alert(1)//").should eq(html)
      Azu::Helpers::Util.truncate_html("<style/>p{} .long{color:red}</style>Hello world", 8, "}*{x:y}")
        .should eq("<style/>p{} .long{color:red}</style>H}*{x:y}")
    end

    it "ends a script where a browser does when it holds a commented nested script" do
      html = "<script><!-- <script>x</script> var long = 12345678; --></script>"
      Azu::Helpers::Util.truncate_html(html + "Hello world", 8).should eq(html + "Hello...")
      Azu::Helpers::Util.truncate_html("<script>a</scripty>b</script >Hello world", 8)
        .should eq("<script>a</scripty>b</script >Hello...")
    end

    it "opens a quoted value only after =, as a browser does" do
      # b's value is x' (no quote opens there), c's is the quoted >: the tag ends at its last >
      tag = %(<a b=x' c='>' d="long visible looking text here">)
      Azu::Helpers::Util.truncate_html(tag + "link</a>", 8).should eq(tag + "link</a>")
      Azu::Helpers::Util.truncate_html(tag + "Hello world</a>", 8).should eq(tag + "Hello...</a>")
      Azu::Helpers::Util.truncate_html(%(<p title=it's>Hello world, it's long</p>), 8)
        .should eq(%(<p title=it's>Hello...</p>))
    end

    it "reads <!--> and <!---> as whole comments and --!> as the end of one" do
      Azu::Helpers::Util.truncate_html("<!--> hello world long text", 8).should eq("<!--> hell...")
      Azu::Helpers::Util.truncate_html("<!--->hello world long text", 8).should eq("<!--->hello...")
      Azu::Helpers::Util.truncate_html("<!-- a --!>hello world long text", 8).should eq("<!-- a --!>hello...")
    end

    it "keeps a CDATA section and the text of a textarea or title whole" do
      Azu::Helpers::Util.truncate_html("<svg><![CDATA[ x > y long text here ]]></svg>Hello world", 8)
        .should eq("<svg><![CDATA[ x > y long text here ]]></svg>Hello...")
      Azu::Helpers::Util.truncate_html("<textarea><b>hello world long</textarea>Hello world", 8)
        .should eq("<textarea><b>hello world long</textarea>Hello...")
    end

    it "closes elements by the name they were opened with" do
      Azu::Helpers::Util.truncate_html("<P>Hello <B>World</B></P>", 10).should eq("<P>Hello <B>W...</b></p>")
      Azu::Helpers::Util.truncate_html("<foo_bar>Hello world long</foo_bar>", 8).should eq("<foo_bar>Hello...</foo_bar>")
      Azu::Helpers::Util.truncate_html("<b><b>Hello</b> world long</b> text", 9).should eq("<b><b>Hello</b> ...</b>")
      Azu::Helpers::Util.truncate_html("</i><p>Hello</x> world long</p>", 8).should eq("</i><p>Hello...</p>")
    end

    it "ends a script, style or textarea only where a browser does" do
      # \v is not HTML white space and İ is not i: neither of these is a closing tag
      [
        %(<script>var a = "</script\v>"; var secret = 1;</script>),
        %(<script>var a = "</scrİpt>"; var secret = 1;</script>),
        %(<style>a::before{content:"</style\v>"} body{color:red}</style>),
        %(<title>a </tİtle> still title text here</title>),
        %(<textarea>a </textarea\v> user text continues here</textarea>),
        %(<script><!-- <script> </script\v> </script> var inside = 12345678; --></script>),
      ].each do |element|
        Azu::Helpers::Util.truncate_html(element + "<p>hello world again</p>", 8)
          .should eq(element + "<p>hello...</p>")
      end
    end

    it "opens a quoted value only where a browser's tokenizer does" do
      # the attribute is named `="b` and its value is the quoted text: the tag ends at the last >
      tag = %(<a ="b="> text in the attribute value">)
      Azu::Helpers::Util.truncate_html(tag + "link text, a long one</a>", 8).should eq(tag + "link ...</a>")
      # x=" is an unquoted value: the tag ends at the first >, and the script that follows is a script
      script = %(<script>var x="</b>"; var code_is_here = 1;</script>)
      Azu::Helpers::Util.truncate_html(%(<a href=x=">) + script + "Hello world</a>", 8)
        .should eq(%(<a href=x=">) + script + "Hello...</a>")
      Azu::Helpers::Util.truncate_html(%(<a=">) + script + "Hello world</a>", 8)
        .should eq(%(<a=">) + script + "Hello...</a>")
    end

    it "ends <!…>, <?…> and </ …> at the first >, quotes or not" do
      script = %(<script>var s=">";var code_is_here=1;</script>)
      Azu::Helpers::Util.truncate_html(%(<!x =">) + script + "Hello world", 8).should eq(%(<!x =">) + script + "Hello...")
      Azu::Helpers::Util.truncate_html(%(<?x =">) + script + "Hello world", 8).should eq(%(<?x =">) + script + "Hello...")
      Azu::Helpers::Util.truncate_html(%(</ x=">) + script + "Hello world", 8).should eq(%(</ x=">) + script + "Hello...")
      # outside svg and math a CDATA section is such a comment too
      Azu::Helpers::Util.truncate_html("<![CDATA[ > Hello world ]]>", 8).should eq("<![CDATA[ > Hell...")
    end

    it "keeps svg and math whole and does not count their text" do
      [
        %(<svg><script><![CDATA[ var s = "</script>"; var code_is_here = 1; ]]></script></svg>),
        %(<svg><style><!-- </style> </svg> comment text here --></style></svg>),
        %(<svg><circle r="1"/><svg/><svg><text>inner</text></svg><text>hello world again</text></svg>),
        %(<math><mspace width="1em"/><mtext>hello world again</mtext></math>),
        %(<svg/>),
      ].each do |element|
        Azu::Helpers::Util.truncate_html(element + "<p>hello world again</p>", 8)
          .should eq(element + "<p>hello...</p>")
      end
    end

    it "does not close twice an element whose closing tag is optional" do
      Azu::Helpers::Util.truncate_html("<p>one<p>two three four five", 10).should eq("<p>one<p>two ...</p>")
      Azu::Helpers::Util.truncate_html("<p>text<div>block text that is long</div>", 12)
        .should eq("<p>text<div>block...</div>")
      Azu::Helpers::Util.truncate_html("<ul><li>one<li>two three four</ul>", 10).should eq("<ul><li>one<li>two ...</li></ul>")
      Azu::Helpers::Util.truncate_html("<ul><li>one<ul><li>two three four</ul></ul>", 10)
        .should eq("<ul><li>one<ul><li>two ...</li></ul></li></ul>")
    end

    it "takes the smallest length as no room, without overflowing" do
      Azu::Helpers::Util.truncate_html("abc", Int32::MIN).should eq("...")
      Azu::Helpers::Util.truncate_html("", Int32::MIN).should eq("")
      Azu::Helpers::Util.truncate_html("<a", -1).should eq("<a")
      Azu::Helpers::Util.truncate_html("abc", Int32::MAX).should eq("abc")
    end

    it "takes time in proportion to the input" do
      html = "<a>" * 40_000 + "</x>" * 40_000 + "y" * 200
      elapsed = Time.measure { Azu::Helpers::Util.truncate_html(html, 100).size.should be > 100 }
      elapsed.should be < 2.seconds
      text = "word " * 200_000
      Azu::Helpers::Util.truncate_html(text, 8).should eq("word ...")
    end

    it "writes the omission as given, or escaped when asked" do
      Azu::Helpers::Util.truncate_html("<p>Hello world</p>", 8, "<i>")
        .should eq("<p>Hello<i></p>")
      Azu::Helpers::Util.truncate_html("<p>Hello world</p>", 8, "<i>", escape_omission: true)
        .should eq("<p>Hello&lt;i&gt;</p>")
    end
  end
end
