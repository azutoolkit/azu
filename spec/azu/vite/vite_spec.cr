require "../../spec_helper"
require "../../../src/azu/vite"
require "file_utils"

private MANIFEST = <<-JSON
  {
    "frontend/app.ts": {"file": "assets/app-4f1c.js", "src": "frontend/app.ts", "isEntry": true,
                        "css": ["assets/app-9a2b.css"], "imports": ["_vendor-77aa.js"]},
    "_vendor-77aa.js": {"file": "assets/vendor-77aa.js", "css": ["assets/vendor-1c1c.css"], "imports": ["_shared-0001.js"]},
    "_shared-0001.js": {"file": "assets/shared-0001.js", "imports": ["_vendor-77aa.js"]},
    "frontend/admin.ts": {"file": "assets/admin-aaaa.js", "isEntry": true, "imports": ["_vendor-77aa.js"]},
    "frontend/print.css": {"file": "assets/print-bbbb.css", "src": "frontend/print.css", "isEntry": true}
  }
  JSON

private def project(strict = false, manifest : String? = MANIFEST, hot : String? = nil, &)
  dir = File.tempname("azu-vite")
  Dir.mkdir_p(File.join(dir, "build", ".vite"))
  File.write(File.join(dir, "build", ".vite", "manifest.json"), manifest) if manifest
  File.write(File.join(dir, "hot"), hot) if hot
  config = Azu::Vite::Configuration.new(-> { strict })
  config.public_directory = dir
  yield config, dir
ensure
  FileUtils.rm_rf(dir) if dir
end

describe Azu::Vite do
  describe "from the manifest" do
    it "writes the entry's styles, its script and preloads for what it imports" do
      project do |config|
        Azu::Vite.tags(["frontend/app.ts"], config).lines.should eq [
          %(<link rel="stylesheet" href="/build/assets/vendor-1c1c.css">),
          %(<link rel="stylesheet" href="/build/assets/app-9a2b.css">),
          %(<script type="module" src="/build/assets/app-4f1c.js"></script>),
          %(<link rel="modulepreload" href="/build/assets/vendor-77aa.js">),
          %(<link rel="modulepreload" href="/build/assets/shared-0001.js">),
        ]
      end
    end

    it "writes a shared chunk once for two entries" do
      project do |config|
        html = Azu::Vite.tags(["frontend/app.ts", "/frontend/admin.ts"], config)
        html.scan("vendor-77aa.js").size.should eq 1
        html.scan("vendor-1c1c.css").size.should eq 1
        html.should contain(%(src="/build/assets/admin-aaaa.js"))
      end
    end

    it "links a style entry as a style sheet" do
      project do |config|
        Azu::Vite.tags(["frontend/print.css"], config).should eq %(<link rel="stylesheet" href="/build/assets/print-bbbb.css">)
      end
    end

    it "serves from the configured base and puts the nonce on scripts and styles" do
      project do |config|
        config.base = "https://cdn.example.com/b"
        html = Azu::Vite.tags(["frontend/app.ts"], config, nonce: %(n"1))
        html.should contain(%(<script type="module" src="https://cdn.example.com/b/assets/app-4f1c.js" nonce="n&quot;1"></script>))
        html.should contain(%(href="https://cdn.example.com/b/assets/app-9a2b.css" nonce="n&quot;1">))
      end
    end

    it "raises for an entry the build does not have, and for a missing manifest" do
      project do |config|
        expect_raises(Azu::Vite::MissingEntry, /frontend\/nope\.ts is not in/) { Azu::Vite.tags(["frontend/nope.ts"], config) }
      end
      project(manifest: nil) do |config|
        expect_raises(Azu::Vite::MissingEntry, /No Vite manifest/) { Azu::Vite.tags(["frontend/app.ts"], config) }
      end
      project(manifest: "[1]") do |config|
        expect_raises(Azu::Vite::Error, /is not a Vite manifest/) { Azu::Vite.tags(["frontend/app.ts"], config) }
      end
    end

    it "reads a rebuilt manifest outside a strict environment, and only once inside one" do
      rebuilt = MANIFEST.gsub("app-4f1c", "app-0000")
      project do |config, dir|
        Azu::Vite.tags(["frontend/app.ts"], config).should contain("app-4f1c")
        path = File.join(dir, "build", ".vite", "manifest.json")
        File.write(path, rebuilt)
        File.touch(path, Time.utc + 5.seconds)
        Azu::Vite.tags(["frontend/app.ts"], config).should contain("app-0000")
      end
      project(strict: true) do |config, dir|
        Azu::Vite.tags(["frontend/app.ts"], config).should contain("app-4f1c")
        path = File.join(dir, "build", ".vite", "manifest.json")
        File.write(path, rebuilt)
        File.touch(path, Time.utc + 5.seconds)
        Azu::Vite.tags(["frontend/app.ts"], config).should contain("app-4f1c")
      end
    end
  end

  describe "with the dev server" do
    it "loads the client and the entries from the address in the hot file" do
      project(hot: "http://localhost:5173/\n") do |config|
        Azu::Vite.tags(["frontend/app.ts", "frontend/print.css"], config).lines.should eq [
          %(<script type="module" src="http://localhost:5173/@vite/client"></script>),
          %(<script type="module" src="http://localhost:5173/frontend/app.ts"></script>),
          %(<link rel="stylesheet" href="http://localhost:5173/frontend/print.css">),
        ]
        Azu::Vite.react_refresh(config).should contain(%(import RefreshRuntime from "http://localhost:5173/@react-refresh"))
      end
    end

    it "ignores the hot file in a strict environment" do
      project(strict: true, hot: "http://localhost:5173") do |config|
        config.dev_server.should be_nil
        Azu::Vite.tags(["frontend/app.ts"], config).should contain("/build/assets/app-4f1c.js")
        Azu::Vite.react_refresh(config).should eq ""
      end
    end

    it "ignores a hot file that does not hold an http address" do
      [%(javascript:alert(1)), %(http://x"><script>), "", "//evil.example"].each do |content|
        project(hot: content) { |config| config.dev_server.should be_nil }
      end
    end
  end

  describe "boot check" do
    it "refuses declared entries the build does not have" do
      project do |config|
        config.entrypoints = ["frontend/app.ts"]
        config.check_boot!
        config.entrypoints = ["frontend/app.ts", "frontend/nope.ts"]
        expect_raises(Azu::Configuration::BootError, /Vite build has no frontend\/nope\.ts/) { config.check_boot! }
      end
    end

    it "wants nothing without declared entries, or while the dev server runs" do
      project(manifest: nil) do |config|
        config.check_boot!
        config.entrypoints = ["frontend/app.ts"]
        expect_raises(Azu::Configuration::BootError, /No Vite manifest/) { config.check_boot! }
      end
      project(manifest: nil, hot: "http://localhost:5173") do |config|
        config.entrypoints = ["frontend/app.ts"]
        config.check_boot!
      end
    end

    it "is part of Configuration#check_boot" do
      config = Azu::Configuration.new
      config.vite.public_directory = File.tempname("azu-vite-none")
      config.vite.entrypoints = ["frontend/app.ts"]
      expect_raises(Azu::Configuration::BootError, /No Vite manifest/) { config.check_boot }
      config.vite.entrypoints.clear
      config.check_boot
    end
  end

  it "registers vite_tags as a template function that prints markup unescaped" do
    project do |config, dir|
      templates = File.join(dir, "templates")
      Dir.mkdir_p(templates)
      File.write(File.join(templates, "page.jinja"), %({{ vite_tags("frontend/admin.ts", nonce=n) }}{{ vite_react_refresh() }}))
      app = Azu::Configuration.new
      app.templates.path = templates
      app.vite.public_directory = dir
      html = Azu.with_config(app) { app.templates.render("page.jinja", {n: "abc"}) }
      html.should contain(%(<script type="module" src="/build/assets/admin-aaaa.js" nonce="abc"></script>))
    end
  end

  it "does not take the entry for the nonce" do
    project do |_config, dir|
      templates = File.join(dir, "templates")
      Dir.mkdir_p(templates)
      File.write(File.join(templates, "page.jinja"), %({{ vite_tags("frontend/admin.ts") }}))
      app = Azu::Configuration.new
      app.templates.path = templates
      app.vite.public_directory = dir
      html = Azu.with_config(app) { app.templates.render("page.jinja") }
      html.should contain(%(<script type="module" src="/build/assets/admin-aaaa.js"></script>))
      html.should_not contain("nonce")
    end
  end
end
