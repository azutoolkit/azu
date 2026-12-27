require "../../spec_helper"

# The exception page, the two error pages, the dev dashboard and the playground (and the welcome page azu_cli
# generates from the same tokens) read as one product: their colour tokens must not drift apart.
private SHARED = %w(bg glass text muted faint accent on-accent focus good warn bad border border-strong hover)

private def tokens(css : String) : Hash(String, String)
  css.scan(/--([a-z0-9-]+):\s*([^;]+);/).to_h { |match| {match[1], normalize(match[2])} }
end

# `0.10` and `0.1` are the same alpha.
private def normalize(value : String) : String
  value.strip.gsub(/(\.\d*?)0+\b/) { |_, match| match[1] == "." ? "" : match[1] }
end

# The light and the dark value of every token, from `light-dark()` declarations.
private def light_dark(css : String) : {Hash(String, String), Hash(String, String)}
  pairs = tokens(css).compact_map do |name, value|
    value.match(/\Alight-dark\((.+),\s*([^,]+)\)\z/).try { |match| {name, {match[1].strip, match[2].strip}} }
  end
  {pairs.to_h { |name, values| {name, values[0]} }, pairs.to_h { |name, values| {name, values[1]} }}
end

# The light tokens of the first `:root` block and the dark ones of the `prefers-color-scheme: dark` block.
private def scheme_blocks(css : String) : {Hash(String, String), Hash(String, String)}
  dark_at = css.index("prefers-color-scheme: dark").not_nil!
  {tokens(css[0, dark_at]), tokens(css[dark_at..].split(/\n\s*\}\s*\n/).first)}
end

private def shared(values : Hash(String, String)) : Hash(String, String)
  values.select { |name, _| SHARED.includes?(name) }
end

# The WCAG 2 contrast ratio of two `#rrggbb` colours.
private def contrast(one : String, other : String) : Float64
  high, low = {luminance(one), luminance(other)}.minmax.reverse
  (high + 0.05) / (low + 0.05)
end

private def luminance(colour : String) : Float64
  red, green, blue = colour.lchop('#').hexbytes.map do |byte|
    part = byte / 255
    part <= 0.03928 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4
  end.to_a
  0.2126 * red + 0.7152 * green + 0.0722 * blue
end

describe "Azu's page themes" do
  dashboard_light, dashboard_dark = light_dark(File.read("src/azu/ui/dashboard.css"))

  it "share the dashboard's tokens on the production error page" do
    light, dark = scheme_blocks(File.read("src/azu/templates/error.html"))

    shared(light).should eq shared(dashboard_light).select { |name, _| light.has_key?(name) }
    shared(dark).should eq shared(dashboard_dark).select { |name, _| dark.has_key?(name) }
    shared(light).size.should be >= 12
  end

  it "share the dashboard's tokens on the development error page without a request" do
    light, dark = light_dark(File.read("src/azu/templates/error_debug.html"))

    shared(light).should eq shared(dashboard_light).select { |name, _| light.has_key?(name) }
    shared(dark).should eq shared(dashboard_dark).select { |name, _| dark.has_key?(name) }
    shared(light).size.should be >= 8
  end

  it "keep text at WCAG AA contrast on every surface of the dashboard" do
    {dashboard_light, dashboard_dark}.each do |colours|
      %w(bg glass hover active).each do |surface|
        %w(text muted faint good warn bad info).each do |name|
          contrast(colours[name], colours[surface]).should be >= 4.5, "--#{name} on --#{surface}"
        end
      end
      contrast(colours["on-accent"], colours["accent"]).should be >= 4.5
      contrast(colours["border-strong"], colours["glass"]).should be >= 3.0
    end
  end

  it "share the dashboard's tokens on the playground" do
    light, dark = scheme_blocks(File.read("playground/public/assets/app.css"))
    common = SHARED.select { |name| light.has_key?(name) && dashboard_light.has_key?(name) && name != "border-strong" }

    common.to_h { |name| {name, light[name]} }.should eq common.to_h { |name| {name, dashboard_light[name]} }
    common.to_h { |name| {name, dark[name]} }.should eq common.to_h { |name| {name, dashboard_dark[name]} }
  end
end
