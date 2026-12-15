require "../spec_helper"

# The allocation patches in `src/azu/templates/crinja_patches.cr` must not change what a template prints. The
# behaviour examples were run against Crinja without the patches too (with `CrinjaText` stubbed by `HTML.escape`
# and `Config::Autoescape#autoescape?`): only the examples that measure or compare identity failed there.
module CrinjaPatchesSpec
  def self.env(autoescape = false, templates = {} of String => String) : Crinja
    env = Crinja.new
    env.loader = Crinja::Loader::HashLoader.new(templates)
    env.config.autoescape.default_for_string = autoescape
    env.config.autoescape.default = autoescape
    env
  end

  def self.render(source : String, variables = {} of String => String, autoescape = false) : String
    env(autoescape).from_string(source).render(variables)
  end

  def self.bytes_per_render(&) : Float64
    100.times { yield }
    before = GC.stats.total_bytes
    500.times { yield }
    (GC.stats.total_bytes - before) / 500
  end
end

describe "Crinja allocation patches" do
  describe "for loops" do
    it "gives every iteration its own variables" do
      source = "{% for n in items %}[{{ seen | default('-') }}{% set seen = n %}{{ seen }}]{% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => [1, 2, 3]}).should eq "[-1][-2][-3]"
    end

    it "keeps the loop's variables out of the surrounding scope" do
      source = "{% for n in items %}{{ n }}{% endfor %}|{{ n | default('none') }}|{{ loop | default('none') }}"
      CrinjaPatchesSpec.render(source, {"items" => [1, 2]}).should eq "12|none|none"
    end

    it "exposes the loop variable" do
      source = "{% for n in items %}{{ loop.index }}/{{ loop.length }}:{{ loop.first }}:{{ loop.last }}:{{ loop.revindex }} {% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => %w[a b c]})
        .should eq "1/3:true:false:3 2/3:false:false:2 3/3:false:true:1 "
    end

    it "nests loops, the inner one seeing the outer one's variables" do
      source = "{% for row in rows %}{% for cell in row %}{{ loop.index }}{{ cell }}{% endfor %}/{{ loop.index }};{% endfor %}"
      CrinjaPatchesSpec.render(source, {"rows" => [%w[a b], %w[c]]}).should eq "1a2b/1;1c/2;"
    end

    it "renders the else branch of an empty loop, and not otherwise" do
      source = "{% for n in items %}{{ n }}{% else %}empty{% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => [] of Int32}).should eq "empty"
      CrinjaPatchesSpec.render(source, {"items" => [7, 8]}).should eq "78"
    end

    it "filters items with a condition" do
      source = "{% for n in items if n > 1 %}{{ n }}{% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => [1, 2, 3]}).should eq "23"
    end

    it "unpacks several item variables" do
      source = "{% for key, value in pairs %}{{ key }}={{ value }};{% endfor %}"
      CrinjaPatchesSpec.render(source, {"pairs" => [["a", "1"], ["b", "2"]]}).should eq "a=1;b=2;"
    end

    it "iterates a dictionary's items and a string's characters" do
      CrinjaPatchesSpec.render("{% for k, v in d %}{{ k }}{{ v }}{% endfor %}", {"d" => {"x" => 1}}).should eq "x1"
      CrinjaPatchesSpec.render("{% for c in s %}{{ c }}.{% endfor %}", {"s" => "ab"}).should eq "a.b."
    end

    it "recurses, each level with its own variables" do
      tree = [{"name" => "a", "children" => [{"name" => "b", "children" => [] of String}]},
              {"name" => "c", "children" => [] of String}]
      source = "{% for node in tree recursive %}{{ node.name }}{{ loop.depth }}({{ loop(node.children) }}){{ node.name }}{% endfor %}"
      env = CrinjaPatchesSpec.env
      env.from_string(source).render({"tree" => Crinja::Value.new(tree)}).should eq "a1(b2()b)ac1()c"
    end

    it "evaluates conditions and sets inside the body" do
      source = "{% for n in items %}{% if n is odd %}{% set label = 'odd' %}{% else %}{% set label = 'even' %}{% endif %}{{ n }}{{ label }} {% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => [1, 2, 3]}).should eq "1odd 2even 3odd "
    end

    it "calls a macro from the body" do
      source = "{% macro cell(v) %}<{{ v }}>{% endmacro %}{% for n in items %}{{ cell(n) }}{% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => [1, 2]}).should eq "<1><2>"
    end

    it "keeps each iteration's variables for a block in the body" do
      templates = {
        "base.html"  => "{% for n in items %}{% block cell scoped %}{{ n }}{% endblock %}{% endfor %}",
        "child.html" => "{% extends 'base.html' %}{% block cell %}[{{ n }}]{% endblock %}",
      }
      env = CrinjaPatchesSpec.env(templates: templates)
      env.get_template("child.html").render({"items" => [1, 2, 3]}).should eq "[1][2][3]"
    end

    it "calls super() from every iteration" do
      templates = {
        "base.html"  => "{% block b %}X{% endblock %}",
        "mid.html"   => "{% extends 'base.html' %}{% block b %}M{{ super() }}{% endblock %}",
        "child.html" => "{% extends 'mid.html' %}{% block b %}{% for i in items %}{{ i }}{{ super() }}{% endfor %}{% endblock %}",
        "cond.html"  => "{% extends 'base.html' %}{% block b %}{% for i in items %}{% if i > 1 %}{{ super() }}{% endif %}{% endfor %}{% endblock %}",
      }
      env = CrinjaPatchesSpec.env(templates: templates)
      env.get_template("child.html").render({"items" => [1, 2, 3]}).should eq "1MX2MX3MX"
      env.get_template("cond.html").render({"items" => [1, 2, 3]}).should eq "XX"
    end

    it "cycles through values" do
      source = "{% for n in items %}{{ loop.cycle('a', 'b') }}{% endfor %}"
      CrinjaPatchesSpec.render(source, {"items" => [1, 2, 3]}).should eq "aba"
    end

    it "renders a loop longer than its output list is sized for" do
      items = (1..5000).to_a
      CrinjaPatchesSpec.render("{% for n in items %}{{ n }},{% endfor %}", {"items" => items}).should eq items.join(",") + ","
    end

    it "includes a template per iteration" do
      templates = {"row.html" => "<{{ n }}>", "page.html" => "{% for n in items %}{% include 'row.html' %}{% endfor %}"}
      env = CrinjaPatchesSpec.env(templates: templates)
      env.get_template("page.html").render({"items" => [1, 2]}).should eq "<1><2>"
    end

    it "renders the same loop twice with different collections" do
      template = CrinjaPatchesSpec.env.from_string("{% for n in items %}{{ n }},{% endfor %}")
      template.render({"items" => [1, 2]}).should eq "1,2,"
      template.render({"items" => %w[x]}).should eq "x,"
      template.render({"items" => [] of String}).should eq ""
    end

    it "shares one context between the iterations of a plain body" do
      template = CrinjaPatchesSpec.env.from_string("{% for n in items %}{% endfor %}")
      few = Crinja::Value.new((1..2).to_a)
      many = Crinja::Value.new((1..202).to_a)
      short = CrinjaPatchesSpec.bytes_per_render { template.render({"items" => few}) }
      long = CrinjaPatchesSpec.bytes_per_render { template.render({"items" => many}) }
      # Crinja's own loop allocates about 1 kB per iteration: 200 more iterations were 200 kB more.
      ((long - short) / 200).should be < 64
    end
  end

  describe "printed values" do
    it "prints numbers as Crinja does" do
      values = {"a" => 12, "b" => -7_i64, "c" => 1.5, "d" => 1.0, "e" => 1e20, "f" => 0.1 + 0.2, "g" => -0.0}
      CrinjaPatchesSpec.render("{{ a }} {{ b }} {{ c }} {{ d }} {{ e }} {{ f }} {{ g }}", values)
        .should eq "12 -7 1.5 1.0 1.0e+20 0.30000000000000004 -0.0"
    end

    it "captures numbers in a set block" do
      CrinjaPatchesSpec.render("{% set x %}{{ 1.5 }}-{{ 2 }}{% endset %}[{{ x }}]").should eq "[1.5-2]"
    end

    it "escapes strings when autoescape is on, and only then" do
      text = {"text" => %(<a href="x">Tom & 'Jerry'</a> é)}
      CrinjaPatchesSpec.render("{{ text }}", text, autoescape: true)
        .should eq "&lt;a href=&quot;x&quot;&gt;Tom &amp; &#39;Jerry&#39;&lt;/a&gt; é"
      CrinjaPatchesSpec.render("{{ text }}", text).should eq %(<a href="x">Tom & 'Jerry'</a> é)
    end

    it "does not escape a safe string twice" do
      CrinjaPatchesSpec.render("{{ text | e }}", {"text" => "<b>"}, autoescape: true).should eq "&lt;b&gt;"
      CrinjaPatchesSpec.render("{{ text | safe }}", {"text" => "<b>"}, autoescape: true).should eq "<b>"
    end

    it "prints none, booleans, lists and dictionaries as Crinja does" do
      values = {"nothing" => nil, "flag" => true, "list" => ["a", 1], "table" => {"k" => "v"}}
      CrinjaPatchesSpec.render("{{ nothing }} {{ flag }} {{ list }} {{ table }}", Crinja.variables(values))
        .should eq "none true ['a', 1] {'k' => 'v'}"
    end

    it "escapes like HTML.escape" do
      ["", "plain", "&", "<>\"'&", "a<b>c", "é<ü>", "tail&", "&head", "'" * 50, "x" * 200 + "<"].each do |text|
        Azu::Templates::CrinjaText.escape(text).should eq HTML.escape(text)
      end
    end

    it "replaces the bytes of an invalid encoding, as HTML.escape does" do
      ["a\xFF", "a\xFF<\xC3", "\xC3", "é\xFFé&"].each do |text|
        Azu::Templates::CrinjaText.escape(text).should eq HTML.escape(text)
      end
      CrinjaPatchesSpec.render("{{ text }}", {"text" => "a\xFF<"}, autoescape: true).should eq "a\uFFFD&lt;"
    end

    it "returns the text itself when it has nothing to escape" do
      text = "nothing to see"
      Azu::Templates::CrinjaText.escape(text).should be text
    end
  end

  describe "names" do
    it "finds filters, tests and functions whatever the case of the name" do
      CrinjaPatchesSpec.render("{{ 'a' | UPPER }}{{ 'B' | Lower }}{{ 'c' | upper }}").should eq "AbC"
      CrinjaPatchesSpec.render("{% if 3 is ODD %}odd{% endif %}").should eq "odd"
      CrinjaPatchesSpec.render("{{ RANGE(3) | join(',') }}").should eq "0,1,2"
    end

    it "reports an unknown filter" do
      expect_raises(Crinja::Error, /nope/) { CrinjaPatchesSpec.render("{{ 1 | nope }}") }
    end

    it "passes keyword arguments and defaults to a filter" do
      CrinjaPatchesSpec.render("{{ none | default('d') }}{{ [3, 1] | sort(reverse=true) | join }}{{ 'a-b' | replace('-', '+') }}")
        .should eq "d31a+b"
    end
  end

  describe "fixed text" do
    it "trims as the tags and the configuration ask, in every render" do
      env = CrinjaPatchesSpec.env
      template = env.from_string("a  {%- if true %}  b  {% endif -%}  c|{% if true %}\nd{% endif %}")
      first = template.render
      first.should eq "a  b  c|\nd"
      template.render.should eq first

      env.config.trim_blocks = true
      template.render.should eq "ab  c|d"
      env.config.trim_blocks = false
      template.render.should eq first
    end
  end

  describe "autoescape by file name" do
    it "decides as Crinja's configuration does" do
      env = CrinjaPatchesSpec.env
      configs = [Crinja::Config::Autoescape.new,
                 Crinja::Config::Autoescape.new(enabled_extensions: ["html"], disabled_extensions: ["txt"], default: true),
                 Crinja::Config::Autoescape.new(default_for_string: true)]
      names = [nil, "", "page.html", "page.HTML", "page.html.jinja", "page.html.j2", "PAGE.HTML.J2", "page.txt",
               "page.txt.jinja", "page.jinja", "page", "dir.html/page", "page.xml", "a.b.html", ".html", "page.j2.html"]
      configs.each do |config|
        names.each do |name|
          template = Crinja::Template.new("x", env, name.to_s, name)
          Azu::Templates::CrinjaText.autoescape?(config, template).should eq config.autoescape?(name)
        end
      end
    end

    it "escapes an html template and not a text one" do
      env = Crinja.new
      Crinja::Template.new("{{ v }}", env, "page.html.jinja", "page.html.jinja").render({"v" => "<"}).should eq "&lt;"
      Crinja::Template.new("{{ v }}", env, "page.txt.jinja", "page.txt.jinja").render({"v" => "<"}).should eq "<"
    end
  end

  describe "the page" do
    it "is the same whatever the size of the page before it" do
      template = CrinjaPatchesSpec.env.from_string("{% for n in items %}{{ n }}{% endfor %}")
      big = (1..500).to_a
      template.render({"items" => big}).should eq big.join
      template.render({"items" => [1]}).should eq "1"
      template.render({"items" => big}).should eq big.join
    end

    it "extends a layout and fills its blocks" do
      templates = {
        "layout.html" => "<h1>{% block title %}Default{% endblock %}</h1>{% block body %}{% endblock %}",
        "page.html"   => "{% extends 'layout.html' %}{% block title %}{{ super() }}: {{ name }}{% endblock %}{% block body %}{% for n in items %}{{ n }}{% endfor %}{% endblock %}",
      }
      env = CrinjaPatchesSpec.env(templates: templates)
      env.get_template("page.html").render({"name" => "Items", "items" => [1, 2]}).should eq "<h1>Default: Items</h1>12"
    end
  end
end
