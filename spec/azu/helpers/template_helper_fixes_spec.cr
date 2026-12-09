require "../../spec_helper"

private def render(source : String, vars = {} of String => Crinja::Value) : String
  crinja = Crinja.new
  Azu::Helpers::Registry.apply_to(crinja)
  vars.each { |name, value| crinja.context[name] = value }
  crinja.from_string(source).render
end

private def language_of(header : String) : String?
  request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept-Language" => header})
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  Azu::Helpers::TemplateContext.new(context).accept_language
end

describe "template helpers" do
  before_each do
    Azu::Helpers::Registry.reset!
    Azu::Helpers::Builtin.register_all
  end

  describe "numbers" do
    it "writes an integer without a fraction, whatever its size" do
      render("{{ 1234567 | number_with_delimiter }}").should eq "1,234,567"
      render("{{ 9007199254740993 | number_with_delimiter }}").should eq "9,007,199,254,740,993"
      render("{{ '1234567' | number_with_delimiter }}").should eq "1,234,567"
      render("{{ 1234.5 | number_with_delimiter }}").should eq "1,234.5"
    end

    it "moves a number that rounds up to a thousand of its unit to the next unit" do
      render("{{ 999950 | number_to_human }}").should eq "1 million"
      render("{{ 999949 | number_to_human }}").should eq "999.9 thousand"
      render("{{ 999950000 | number_to_human }}").should eq "1 billion"
      render("{{ 1500 | number_to_human }}").should eq "1.5 thousand"
      render("{{ 999 | number_to_human }}").should eq "999"
    end

    it "renders nothing for a value that is no number" do
      render("{{ none | currency }}").should eq ""
      render("{{ '' | currency }}").should eq ""
      render("{{ 'abc' | number_with_delimiter }}").should eq ""
      render("{{ none | percentage }}").should eq ""
      render("{{ x | percentage }}", {"x" => Crinja::Value.new(Float64::NAN)}).should eq ""
      render("{{ x | number_to_human }}", {"x" => Crinja::Value.new(Float64::INFINITY)}).should eq ""
      render("{{ 0 | currency }}").should eq "$0.00"
    end
  end

  describe "attributes" do
    it "treats true and false as values, except for the attributes that are on by being present" do
      Azu::Helpers::Util.tag_attributes({"value" => "true"}).should eq %(value="true")
      Azu::Helpers::Util.tag_attributes({"aria-hidden" => "false", "data-open" => "true"}).should eq %(aria-hidden="false" data-open="true")
      Azu::Helpers::Util.tag_attributes({"disabled" => "true", "checked" => "false"}).should eq "disabled"
    end

    it "keeps a field whose value is the word true" do
      render(%({{ text_field("user", "answer", value="true") }})).should contain %(value="true")
      render(%({{ hidden_field("user", "flag", value="false") }})).should contain %(value="false")
    end

    it "writes the data attributes of every form field helper" do
      data = %(data={"controller": "field"})
      {
        %({{ text_field("u", "a", #{data}) }}),
        %({{ textarea("u", "a", #{data}) }}),
        %({{ checkbox("u", "a", #{data}) }}),
        %({{ radio_button("u", "a", value="x", #{data}) }}),
        %({{ select_field("u", "a", options=["x"], #{data}) }}),
        %({{ submit_button("Go", #{data}) }}),
      }.each do |source|
        render(source).should contain %(data-controller="field")
      end
    end
  end

  describe "dates" do
    it "renders nothing for a date that is missing or unreadable, not the current time" do
      render("{{ none | date_format('%Y') }}").should eq ""
      render("{{ 'not a date' | date_format('%Y') }}").should eq ""
      render("{{ none | time_ago }}").should eq ""
      render("{{ '' | relative_time }}").should eq ""
      render("{{ time_tag(time='nope') }}").should eq ""
      render("{{ distance_of_time_between(from_time='nope') }}").should eq ""
      render("{{ none | l('date.short') }}").should eq ""
      render("{{ '2024-03-05' | date_format('%Y-%m-%d') }}").should eq "2024-03-05"
    end

    it "still answers the current time from Util.parse_time, and nil from parse_time?" do
      Azu::Helpers::Util.parse_time(nil).should be_close(Time.utc, 5.seconds)
      Azu::Helpers::Util.parse_time?(nil).should be_nil
      Azu::Helpers::Util.parse_time?("nope").should be_nil
      Azu::Helpers::Util.parse_time?("2024-03-05").should eq Time.utc(2024, 3, 5)
    end
  end

  describe "auto_link" do
    it "links an address inside a URL once, as part of the URL" do
      html = render("{{ 'see https://example.com/?to=bob@example.com now' | auto_link }}")

      html.scan("<a ").size.should eq 1
      html.should contain %(href="https://example.com/?to=bob@example.com")
      html.should_not contain "mailto:"
    end

    it "still links a URL and an address that stand apart" do
      html = render("{{ 'https://example.com or bob@example.com' | auto_link }}")

      html.should contain %(<a href="https://example.com")
      html.should contain %(<a href="mailto:bob@example.com">bob@example.com</a>)
    end
  end

  describe "Accept-Language" do
    it "takes the language with the highest weight, not the first one listed" do
      language_of("en;q=0.5, fr").should eq "fr"
      language_of("en-US,en;q=0.9,es;q=0.8").should eq "en"
      language_of("da;q=0.3, es-MX;q=0.8, *;q=0.9").should eq "es"
      language_of("en;q=0").should be_nil
      language_of("*").should be_nil
    end
  end
end

describe Azu::Helpers::I18n do
  around_each do |example|
    dir = File.tempname("azu-i18n")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "all.yml"), <<-YAML)
    en:
      greeting: "Hello, %{name}! You have %{count} of %{total}."
      only_english: "English"
    es:
      greeting: "Hola, %{name}!"
      only_spanish: "Solo"
    YAML
    Azu::Helpers::I18n.reset!
    Azu::Helpers::I18n.configure do |config|
      config.load_path = [dir]
      config.default_locale = "en"
      config.available_locales = ["en", "es"]
    end
    begin
      example.run
    ensure
      Azu::Helpers::I18n.reset!
      FileUtils.rm_rf(dir)
    end
  end

  it "falls back from a regional locale to its language before the default locale" do
    Azu::Helpers::I18n.t("only_spanish", locale: "es-MX").should eq "Solo"
    Azu::Helpers::I18n.t("greeting", locale: "es_MX", name: "Ana").should eq "Hola, Ana!"
    Azu::Helpers::I18n.t("only_english", locale: "es-MX").should eq "English"
  end

  it "fills each placeholder once: a value that holds a placeholder is text" do
    text = Azu::Helpers::I18n.t("greeting", count: 2, name: "%{total}", total: "9")

    text.should eq "Hello, %{total}! You have 2 of 9."
  end

  it "leaves a placeholder nothing was given for as written" do
    Azu::Helpers::I18n.t("greeting", name: "Ana").should eq "Hello, Ana! You have %{count} of %{total}."
  end

  it "never shows a reader an empty table while it reloads" do
    Azu::Helpers::I18n.t("only_english").should eq "English"
    missing = Atomic(Int32).new(0)
    done = ::Channel(Nil).new
    spawn do
      200.times do
        missing.add(1) unless Azu::Helpers::I18n.t("only_english") == "English"
        Fiber.yield
      end
      done.send(nil)
    end
    20.times { Azu::Helpers::I18n.reload!; Fiber.yield }
    done.receive

    missing.get.should eq 0
  end

  it "writes a number without an exponent, and the smallest integer without overflowing" do
    Azu::Helpers::Util.number_with_delimiter(1e15).should eq "1,000,000,000,000,000"
    Azu::Helpers::Util.number_with_delimiter(1e20).should eq "100,000,000,000,000,000,000"
    Azu::Helpers::Util.number_with_delimiter(0.00001).should eq "0.00001"
    Azu::Helpers::Util.number_with_delimiter(-1234.5).should eq "-1,234.5"
    Azu::Helpers::Util.number_with_delimiter(Int64::MIN).should eq "-9,223,372,036,854,775,808"
    Azu::Helpers::Util.currency(1e20).should eq "$100,000,000,000,000,000,000.00"
  end

  it "reads a time of nothing for a number of seconds no Time holds" do
    Azu::Helpers::Util.parse_time?("99999999999999999999").should be_nil
    Azu::Helpers::Util.parse_time?("9999999999999999").should be_nil
    Azu::Helpers::Util.parse_time?(99_999_999_999_999_999_i64).should be_nil
    Azu::Helpers::Util.parse_time?("1705276800").should eq Time.unix(1_705_276_800)
  end

  it "reads the q of Accept-Language in any case and spacing, and a q that is no weight as 1" do
    language = ->(header : String) do
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept-Language" => header})
      Azu::Helpers::TemplateContext.new(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))).accept_language
    end

    language.call("en;Q=0.9").should eq "en"
    language.call("es;q=abc").should eq "es"
    language.call("en; q = 0.8, fr;q=0.9").should eq "fr"
    language.call("en;x=1;q=0.2, de;q=0.3").should eq "de"
    language.call("fr, en;q=5").should eq "fr"
    language.call("en;q=0, fr;q=0.1").should eq "fr"
  end
end
