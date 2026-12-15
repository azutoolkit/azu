require "../../../spec_helper"

# What the helpers print when the values come from a user. The environment here is Crinja's default (no
# autoescape), so every escape asserted below is the helper's own.
private def render(source : String, data = {} of String => Crinja::Value) : String
  crinja = Crinja.new
  Azu::Helpers::Registry.apply_to(crinja)
  crinja.from_string(source).render(data)
end

private ATTACK = "<script>alert(1)</script>"

describe "helper output encoding" do
  before_each do
    Azu::Helpers::Registry.reset!
    Azu::Helpers::Builtin.register_all
  end

  describe "highlight" do
    it "escapes the text before it marks the result safe" do
      render("{{ x | highlight('alert') }}", {"x" => ATTACK}).should eq "&lt;script&gt;<mark>alert</mark>(1)&lt;/script&gt;"
    end

    it "escapes the text when the phrase is empty or absent from the text" do
      render("{{ x | highlight('') }}", {"x" => ATTACK}).should eq "&lt;script&gt;alert(1)&lt;/script&gt;"
      render("{{ x | highlight('zzz') }}", {"x" => ATTACK}).should eq "&lt;script&gt;alert(1)&lt;/script&gt;"
    end

    it "escapes the phrase and the matched text, and finds the phrase in the raw text" do
      render("{{ x | highlight('<b>') }}", {"x" => "a <b> & <B>"}).should eq "a <mark>&lt;b&gt;</mark> &amp; <mark>&lt;B&gt;</mark>"
      render("{{ x | highlight(p) }}", {"x" => "Tom & Jerry", "p" => "&"}).should eq "Tom <mark>&amp;</mark> Jerry"
    end

    it "does not cut an entity in half" do
      render("{{ x | highlight('amp') }}", {"x" => "a & b amp"}).should eq "a &amp; b <mark>amp</mark>"
    end

    it "keeps the markup of the highlighter argument, which the template author wrote" do
      render("{{ x | highlight('b', highlighter='<em class=\"hit\">\\\\0</em>') }}", {"x" => "a<b"}).should eq %(a&lt;<em class="hit">b</em>)
    end

    it "takes text that is already escaped (a SafeString) as it is" do
      render("{{ (x | e) | highlight('b') }}", {"x" => "a<b"}).should eq "a&lt;<mark>b</mark>"
    end
  end

  describe "content_tag" do
    it "escapes the content" do
      render("{{ content_tag(name='p', content=x) }}", {"x" => ATTACK}).should eq "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>"
    end

    it "does not escape content that is already safe (a helper's output, | safe)" do
      render("{{ content_tag(name='p', content=link_to('a', '/')) }}").should eq %(<p><a href="/">a</a></p>)
      render("{{ content_tag(name='p', content=x | safe) }}", {"x" => "<b>"}).should eq "<p><b></p>"
    end

    it "escapes the attribute values" do
      render("{{ content_tag(name='p', content='x', class=x) }}", {"x" => %("><script>)}).should eq %(<p class="&quot;&gt;&lt;script&gt;">x</p>)
    end
  end

  describe "attribute and tag names" do
    it "drops an attribute whose name is not a name" do
      attrs = {
        "class"                     => "ok",
        "data-id"                   => "1",
        "aria-label"                => "l",
        "xlink:href"                => "#a",
        "x onmouseover=alert(1) y"  => "1",
        "x\"onmouseover=\"alert(1)" => "1",
        "x>"                        => "1",
        "x/y"                       => "1",
        "1abc"                      => "1",
        ""                          => "1",
        "a\nb"                      => "1",
      }
      Azu::Helpers::Util.tag_attributes(attrs).should eq %(class="ok" data-id="1" aria-label="l" xlink:href="#a")
    end

    it "keeps the boolean attribute rules for valid names" do
      Azu::Helpers::Util.tag_attributes({"disabled" => "true", "hidden" => "false", "x" => "1"}).should eq %(disabled x="1")
    end

    it "refuses a tag name that is not a name" do
      ["script src=x onerror=alert(1)", "a>", "", "1p", "p/"].each do |name|
        expect_raises(ArgumentError) { Azu::Helpers::Util.tag(name, {} of String => String, "x") }
        expect_raises(ArgumentError) { Azu::Helpers::Util.void_tag(name) }
      end
      Azu::Helpers::Util.tag("my-element", {} of String => String, "x").should eq "<my-element>x</my-element>"
    end

    it "applies to the attributes a template passes to content_tag" do
      render("{{ content_tag(name='p', content='x', attrs=a, data=d) }}", {
        "a" => {"title" => "t", "x onclick=alert(1) y" => "1"},
        "d" => {"ok" => "1", "a b onfocus=alert(1)" => "2"},
      }).should eq %(<p data-ok="1" title="t">x</p>)
      expect_raises(Exception) { render("{{ content_tag(name=n, content='x') }}", {"n" => "script src=//evil/x.js"}) }
    end

    it "escapes the remaining raw interpolations of the form and asset helpers" do
      render("{{ checkbox('u', x, label='l') }}", {"x" => %(a"><b>)}).should_not contain %("><b>)
      render("{{ checkbox('u', 'ok', id=x, label='l') }}", {"x" => %(a"><b>)}).should_not contain %("><b>)
      render("{{ hidden_field('u', x) }}", {"x" => %(a"><b>)}).should_not contain %("><b>)
      render("{{ inline_svg('missing-azu-file.svg', class=x, id=x, width=x, height=x) }}", {"x" => %(a"><b>)}).should_not contain %("><b>)
      render("{{ time_tag(time=0, format=x) }}", {"x" => "<b>%Y"}).should contain "&lt;b&gt;1970"
    end

    it "escapes the CSRF token in every helper that prints it" do
      data = {"csrf_token" => %(t"><b>)}
      ["csrf_field()", "csrf_meta()", "button_to('Del', '/x')"].each do |call|
        render("{{ #{call} }}", data).should_not contain %("><b>)
      end
    end
  end

  describe "URL attributes" do
    unsafe = [
      "javascript:alert(1)", "JavaScript:alert(1)", "JAVASCRIPT:alert(1)", "  javascript:alert(1)", "\tjavascript:alert(1)",
      "java\tscript:alert(1)", "java\nscript:alert(1)", "java\r\nscript:alert(1)", "\u0001javascript:alert(1)", "\u0000javascript:alert(1)",
      "jav ascript:alert(1)", "javascript :alert(1)", "data:text/html,<script>alert(1)</script>", "DATA:text/html;base64,PHNjcmlwdD4=",
      "vbscript:msgbox(1)", "VbScript:x", "file:///etc/passwd", "blob:https://x/y", "ftp://x/y", "view-source:https://x", "foo:bar",
    ]
    safe = [
      "/", "/a/b?x=1&y=2#frag", "#frag", "?q=1", "a/b", "./a:b", "../x", "//cdn.example.com/x", "", "http://example.com", "https://example.com/a",
      "HTTPS://EXAMPLE.COM", "mailto:a@example.com", "MAILTO:a@example.com", "tel:+15551234", "/search?q=javascript:alert(1)", "/a#javascript:x",
    ]

    it "Util.safe_url keeps http, https, mailto, tel, relative paths and fragments" do
      safe.each { |url| Azu::Helpers::Util.safe_url(url).should eq(url), url.inspect }
    end

    it "Util.safe_url replaces every other scheme, whatever the case or the control characters in it" do
      unsafe.each do |url|
        Azu::Helpers::Util.safe_url(url).should eq("#"), url.inspect
        Azu::Helpers::Util.safe_url(url, "about:invalid").should eq("about:invalid"), url.inspect
      end
    end

    it "link_to never prints an unsafe href" do
      unsafe.each do |url|
        render("{{ link_to('site', u) }}", {"u" => url}).should eq(%(<a href="#">site</a>)), url.inspect
      end
      safe.each do |url|
        render("{{ link_to('site', u) }}", {"u" => url}).should eq(%(<a href="#{HTML.escape(url)}">site</a>)), url.inspect
      end
    end

    it "button_to and form_tag never print an unsafe action" do
      unsafe.each do |url|
        render("{{ button_to('Go', u) }}", {"u" => url}).should contain(%(action="about:invalid")), url.inspect
        render("{{ form_tag(u) }}", {"u" => url}).should contain(%(action="about:invalid")), url.inspect
      end
      render("{{ button_to('Go', '/posts/1', method='delete') }}").should contain %(action="/posts/1")
      render("{{ form_tag('/users') }}").should contain %(action="/users")
    end

    it "does not decode entities, so an encoded scheme stays text" do
      render("{{ link_to('x', u) }}", {"u" => "&#106;avascript:alert(1)"}).should eq %(<a href="&amp;#106;avascript:alert(1)">x</a>)
      render("{{ link_to('x', u) }}", {"u" => "javascript&colon;alert(1)"}).should eq %(<a href="javascript&amp;colon;alert(1)">x</a>)
      render("{{ link_to('x', u) }}", {"u" => "%6Aavascript:alert(1)"}).should eq %(<a href="%6Aavascript:alert(1)">x</a>)
    end

    it "keeps the quote out of the attribute" do
      render("{{ link_to('x', u) }}", {"u" => %(/a" onclick="alert(1))}).should eq %(<a href="/a&quot; onclick=&quot;alert(1)">x</a>)
    end

    it "mail_to builds its own mailto: URL" do
      render("{{ mail_to(e) }}", {"e" => "javascript:alert(1)"}).should contain %(href="mailto:javascript:alert(1)")
    end

    it "asset helpers prefix anything that is not an http(s) or absolute URL, so a scheme is never the start" do
      unsafe.reject { |url| url.starts_with?("ftp") || url.includes?('\u0000') }.each do |url|
        ["image_tag(u)", "stylesheet_tag(u)", "javascript_tag(u)", "favicon_tag(u)", "preload_tag(u, as='image')"].each do |call|
          out = render("{{ #{call} }}", {"u" => url})
          out.should_not match(/(src|href)="\s*[a-z]*script:/i), "#{call} #{url.inspect}"
          out.should_not match(/(src|href)="\s*data:/i), "#{call} #{url.inspect}"
          out.should match(/(src|href)="\/assets\//), "#{call} #{url.inspect}"
        end
      end
    end
  end

  describe "markup filters keep safe input safe and validate names" do
    it "truncate_html returns SafeString for SafeString input (the autoescaped result is not escaped again)" do
      render("{{ (x | safe) | truncate_html(100) }}", {"x" => "<p>Hello <b>World</b></p>"}).should eq "<p>Hello <b>World</b></p>"
      crinja = Crinja.new
      Azu::Helpers::Registry.apply_to(crinja)
      crinja.config.autoescape = Crinja::Config::Autoescape.new(default_for_string: true)
      crinja.from_string("{{ (x | safe) | truncate_html(100) }}").render({"x" => "<p>Hi</p>"}).should eq "<p>Hi</p>"
      crinja.from_string("{{ x | truncate_html(100) }}").render({"x" => "<p>Hi</p>"}).should eq "&lt;p&gt;Hi&lt;/p&gt;"
    end

    it "simple_format refuses a tag name and drops attribute names that are not names" do
      expect_raises(Exception) { render("{{ x | simple_format(tag=t) }}", {"x" => "a", "t" => "p onclick=alert(1)"}) }
      render("{{ x | simple_format(html_attrs=a) }}", {"x" => "a", "a" => {"class" => "c", "x onclick=alert(1) y" => "1"}}).should eq %(<p class="c">a</p>)
    end

    it "auto_link drops attribute names that are not names" do
      out = render("{{ x | auto_link(link_attrs=a) }}", {"x" => "see https://example.com", "a" => {"class" => "c", "x onclick=alert(1) y" => "1"}})
      out.should_not contain "onclick"
      out.should contain %(class="c")
    end
  end

  describe "truncate_html omission" do
    it "escapes the omission when the input is safe (the result is marked safe)" do
      out = render("{{ (x | safe) | truncate_html(30, omission=o) }}", {"x" => "<p>Hello world, this is a long text</p>", "o" => "<script>alert(1)</script>"})
      out.should eq "<p>Hello&lt;script&gt;alert(1)&lt;/script&gt;</p>"
      render("{{ (x | safe) | truncate_html(8) }}", {"x" => "<p>Hello world</p>"}).should eq "<p>Hello...</p>"
      render("{{ (x | safe) | truncate_html(50) }}", {"x" => "<p>Hello</p>"}).should eq "<p>Hello</p>"
    end

    it "escapes the omission wherever the cut is, and the whole result when the input is not safe" do
      hostile = %("><img src=x onerror=alert(1)>)
      out = render("{{ (x | safe) | truncate_html(40, omission=o) }}", {"x" => %(<div><a href="/x">Hello world, this is a long text that goes on and on</a></div>), "o" => hostile})
      out.should eq %(<div><a href="/x">Hello worl&quot;&gt;&lt;img src=x onerror=alert(1)&gt;</a></div>)
      crinja = Crinja.new
      Azu::Helpers::Registry.apply_to(crinja)
      crinja.config.autoescape = Crinja::Config::Autoescape.new(default_for_string: true)
      crinja.from_string("{{ x | truncate_html(10) }}").render({"x" => "<p>Hello <b>World</b></p>"})
        .should eq "&lt;p&gt;Hello &lt;b&gt;W...&lt;/b&gt;&lt;/p&gt;"
    end
  end

  describe "urlize (Crinja's builds links from raw text and accepts any scheme)" do
    it "escapes the text around the links" do
      render("{{ x | urlize }}", {"x" => "<script>alert(1)</script> https://example.com/a?x=1&y=2 <b>"}).should eq(
        %(&lt;script&gt;alert(1)&lt;/script&gt; <a href="https://example.com/a?x=1&amp;y=2" rel="noopener">https://example.com/a?x=1&amp;y=2</a> &lt;b&gt;))
    end

    it "links only http, https and www. addresses" do
      render("{{ x | urlize }}", {"x" => "javascript://%0aalert(1) data://x vbscript://y"}).should_not contain "<a "
      render("{{ x | urlize }}", {"x" => "go www.example.com now"}).should contain %(<a href="http://www.example.com" rel="noopener">www.example.com</a>)
      render("{{ x | urlize }}", {"x" => "HTTPS://EXAMPLE.COM"}).should contain %(<a href="HTTPS://EXAMPLE.COM")
    end

    it "leaves tags, attributes and existing links of safe markup alone" do
      html = %(<a href="https://a.com">https://a.com</a> <img src="https://b.com/x.png" alt="https://c.com"> see https://d.com)
      render("{{ (x | safe) | urlize }}", {"x" => html}).should eq(
        %(<a href="https://a.com">https://a.com</a> <img src="https://b.com/x.png" alt="https://c.com"> see <a href="https://d.com" rel="noopener">https://d.com</a>))
    end

    describe "markup that is safe on purpose" do
      safe_urlize = ->(html : String) { render("{{ (x | safe) | urlize }}", {"x" => html}) }

      it "does not end a tag at a > inside a quoted attribute" do
        html = %(<img src=x alt="> http://x/onerror=alert(1)//"> end)
        safe_urlize.call(html).should eq html
        single = %(<img src=x alt='> http://x/onerror=alert(1)//'> end)
        safe_urlize.call(single).should eq single
      end

      it "copies an unterminated tag as it is" do
        html = %(<img alt="http://a.com)
        safe_urlize.call(html).should eq html
        safe_urlize.call("<b http://a.com").should_not contain "<a "
      end

      it "reads upper case tags" do
        html = %(<A HREF="https://a.com">https://a.com</A> <IMG ALT="> https://b.com"> https://c.com)
        safe_urlize.call(html).should eq(
          %(<A HREF="https://a.com">https://a.com</A> <IMG ALT="> https://b.com"> <a href="https://c.com" rel="noopener">https://c.com</a>))
      end

      it "counts <a/href=x> as an anchor" do
        html = %(<a/href=x>https://a.com</a> https://b.com)
        safe_urlize.call(html).should eq(
          %(<a/href=x>https://a.com</a> <a href="https://b.com" rel="noopener">https://b.com</a>))
      end

      it "does not link the text of script, style and textarea blocks" do
        {"script", "style", "textarea", "SCRIPT"}.each do |tag|
          html = "<#{tag}>var u = 'https://a.com';</#{tag}> https://b.com"
          safe_urlize.call(html).should eq(
            %(<#{tag}>var u = 'https://a.com';</#{tag}> <a href="https://b.com" rel="noopener">https://b.com</a>))
        end
      end

      it "skips comments and CDATA" do
        html = "<!-- https://a.com > https://b.com --> https://c.com <![CDATA[ https://d.com ]]>"
        safe_urlize.call(html).should eq(
          %(<!-- https://a.com > https://b.com --> <a href="https://c.com" rel="noopener">https://c.com</a> <![CDATA[ https://d.com ]]>))
      end

      it "reads a comment the way a browser does" do
        safe_urlize.call("<!--?>http://a.com").should eq "<!--?>http://a.com"
        safe_urlize.call("<!--x --!> http://a.com").should eq %(<!--x --!> <a href="http://a.com" rel="noopener">http://a.com</a>)
        safe_urlize.call("<!--> http://a.com").should eq %(<!--> <a href="http://a.com" rel="noopener">http://a.com</a>)
        safe_urlize.call("<!--x http://a.com").should eq "<!--x http://a.com"
      end

      it "does not link the text of title, noscript, xmp, iframe, noembed, noframes and plaintext" do
        {"title", "noscript", "xmp", "iframe", "noembed", "noframes"}.each do |tag|
          safe_urlize.call("<#{tag}>http://a.com</#{tag}> http://b.com").should eq(
            %(<#{tag}>http://a.com</#{tag}> <a href="http://b.com" rel="noopener">http://b.com</a>))
        end
        safe_urlize.call("<plaintext>http://a.com</plaintext> http://b.com").should eq "<plaintext>http://a.com</plaintext> http://b.com"
      end

      it "does not let a stray < swallow the tag after it" do
        safe_urlize.call("<<script>http://x</script> http://y").should eq %(<<script>http://x</script> <a href="http://y" rel="noopener">http://y</a>)
        safe_urlize.call("x < y <a href=z>http://q</a>").should eq "x < y <a href=z>http://q</a>"
      end

      it "closes an anchor only on whitespace HTML knows" do
        safe_urlize.call("<a href=x>t</a\x0b> http://a.com").should eq "<a href=x>t</a\x0b> http://a.com"
        safe_urlize.call("<a href=x>t</a\n> http://a.com").should eq %(<a href=x>t</a\n> <a href="http://a.com" rel="noopener">http://a.com</a>)
      end

      it "does not raise on invalid UTF-8" do
        bad = String.new(Bytes[0x3c, 0x61, 0x20, 0xff, 0x3e, 0xc3]) + " http://a.com"
        safe_urlize.call(bad).should contain "http://a.com"
      end

      it "survives one huge tag, attribute value or data URI" do
        {"<a title=#{"x" * 100_000}>", %(<a title="#{"x" * 100_000}">), %(<img src="data:image/png;base64,#{"A" * 100_000}">),
         "<a " + "x " * 50_000 + ">", "<a title=" + "x" * 100_000}.each do |html|
          safe_urlize.call(html + " http://a.com").should contain "http://a.com"
        end
      end

      it "ignores </a> and <a> inside a raw text element" do
        safe_urlize.call("<a href=x><iframe></a></iframe> http://a.com").should eq "<a href=x><iframe></a></iframe> http://a.com"
        safe_urlize.call("<a href=x><xmp></a></xmp> http://a.com</a> http://b.com").should eq(
          %(<a href=x><xmp></a></xmp> http://a.com</a> <a href="http://b.com" rel="noopener">http://b.com</a>))
        safe_urlize.call("<iframe><a href=x></iframe> http://a.com").should eq(
          %(<iframe><a href=x></iframe> <a href="http://a.com" rel="noopener">http://a.com</a>))
      end

      it "returns a single comment, CDATA section or tag too large for the regex engine unlinked instead of raising" do
        # The leading address is linked unless the whole text falls back, so only the rescue can satisfy the assertion.
        {"<!--" + "-" * 8_000_000, "<!--" + "--!x" * 3_000_000, "<![CDATA[" + "]" * 12_000_000, %(<a x=") + %("x) * 8_000_000}.each do |html|
          safe_urlize.call("http://p.com " + html).should_not contain "<a href="
        end
        # Unsafe input is escaped first, so its markup is plain text and never reaches the fallback.
        render("{{ x | urlize }}", {"x" => "http://p.com <!--" + "-" * 8_000_000}).should start_with %(<a href="http://p.com")
      end

      it "stays fast on 1 MB of nasty markup" do
        shapes = {
          "<!--x>" * 170_000, "<![CDATA[x>" * 95_000, "<!-- a -- > " * 85_000, "<" * 1_000_000, "< " * 500_000, %(<a ") * 330_000,
          "<script>" + "<a>" * 330_000, "<a x='" * 170_000, "<a " + "x" * 1_000_000,
        }
        shapes.each do |html|
          elapsed = Time.measure { safe_urlize.call(html) }
          elapsed.should be < 5.seconds
        end
      end

      it "links the text around a stray < and >" do
        safe_urlize.call("x < y > https://a.com").should eq %(x < y > <a href="https://a.com" rel="noopener">https://a.com</a>)
      end
    end

    it "keeps a quote out of the href" do
      out = render("{{ x | urlize }}", {"x" => %(https://a.com/"onmouseover="alert(1))})
      out.should_not contain %(" onmouseover)
      out.should_not match(/href="[^"]*"[^>]*onmouseover/)
    end

    it "takes target, rel, nofollow and trim_url_limit, and text that is already safe as it is" do
      render("{{ x | urlize(target='_blank', nofollow=true) }}", {"x" => "https://a.com"}).should eq %(<a href="https://a.com" rel="nofollow noopener" target="_blank">https://a.com</a>)
      render("{{ x | urlize(trim_url_limit=10) }}", {"x" => "https://example.com/long/path"}).should contain ">https://...</a>"
      render("{{ (x | e) | urlize }}", {"x" => "a<b https://a.com"}).should eq %(a&lt;b <a href="https://a.com" rel="noopener">https://a.com</a>)
    end
  end

  describe "confirm text in a JavaScript attribute" do
    attack = "x'); alert(1); ('"

    it "Util.js_string_escape leaves plain text alone and escapes what can end a string or a script" do
      Azu::Helpers::Util.js_string_escape("Are you sure?").should eq "Are you sure?"
      Azu::Helpers::Util.js_string_escape("a'b\"c\\d\ne</script>&").should eq(
        "a\\u0027b\\u0022c\\u005cd\\u000ae\\u003c\\u002fscript\\u003e\\u0026")
    end

    it "button_to cannot be broken out of the confirm string (HTML decodes entities before JavaScript runs)" do
      out = render("{{ button_to('Del', '/x', confirm=c) }}", {"c" => attack})
      out.should contain %{onsubmit="return confirm(&#39;x\\u0027); alert(1); (\\u0027&#39;);"}
      out.should_not contain "&amp;#39;"
    end
  end
end
