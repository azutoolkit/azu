# Vite assets: `require "azu/vite"` adds the `vite_tags` template function.
#
#   {{ vite_tags("frontend/app.ts") }}
#
# While `vite` runs (its plugin writes `public/hot`) the tags load from the dev server, with hot module
# replacement. Otherwise they come from the build's manifest (`public/build/.vite/manifest.json`): the
# entry's script, its style sheets and `modulepreload` links for what it imports.
require "json"
require "html"
require "../../azu"
require "./manifest"
require "./configuration"

module Azu
  module Vite
    class Error < Exception
    end

    # The manifest has no such entry (or there is no manifest): the build is missing or older than the template.
    class MissingEntry < Error
    end

    def self.config : Configuration
      Azu.current_config.vite
    end

    # The tags that load *entries*. *nonce* is put on every script and style tag (for a Content-Security-Policy).
    def self.tags(entries : Enumerable(String), config : Configuration = Vite.config, nonce : String? = nil) : String
      if origin = config.dev_server
        dev_tags(entries, origin, nonce)
      else
        config.manifest.tags(entries, config.base, nonce)
      end
    end

    # The preamble `@vitejs/plugin-react` needs before the first module; empty unless the dev server runs.
    def self.react_refresh(config : Configuration = Vite.config, nonce : String? = nil) : String
      origin = config.dev_server
      return "" unless origin
      [
        %(<script type="module"#{nonce_attribute(nonce)}>),
        "import RefreshRuntime from #{"#{origin}/@react-refresh".to_json.gsub("</", "<\\/")}",
        "RefreshRuntime.injectIntoGlobalHook(window)",
        "window.$RefreshReg$ = () => {}",
        "window.$RefreshSig$ = () => (type) => type",
        "window.__vite_plugin_react_preamble_installed__ = true",
        "</script>",
      ].join('\n')
    end

    protected def self.nonce_attribute(nonce : String?) : String
      nonce ? %( nonce="#{HTML.escape(nonce)}") : ""
    end

    protected def self.script(src : String, nonce : String?) : String
      %(<script type="module" src="#{HTML.escape(src)}"#{nonce_attribute(nonce)}></script>)
    end

    protected def self.stylesheet(href : String, nonce : String?) : String
      %(<link rel="stylesheet" href="#{HTML.escape(href)}"#{nonce_attribute(nonce)}>)
    end

    private def self.dev_tags(entries : Enumerable(String), origin : String, nonce : String?) : String
      String.build do |io|
        io << script("#{origin}/@vite/client", nonce)
        entries.each do |entry|
          url = "#{origin}/#{entry.lstrip('/')}"
          io << '\n' << (Manifest.style?(entry) ? stylesheet(url, nonce) : script(url, nonce))
        end
      end
    end

    private def self.register : Nil
      # No declared parameters: a declared `nonce` would take the first positional argument, the entry.
      tags = Crinja.function(:vite_tags) do
        entries = arguments.varargs.map(&.to_s)
        nonce = arguments.kwargs["nonce"]?
        Crinja::SafeString.new(Vite.tags(entries, nonce: (nonce.nil? || nonce.none?) ? nil : nonce.to_s))
      end
      Helpers::Registry.register_function(:vite_tags, tags)

      refresh = Crinja.function({nonce: nil}, :vite_react_refresh) do
        nonce = arguments["nonce"]
        Crinja::SafeString.new(Vite.react_refresh(nonce: nonce.none? ? nil : nonce.to_s))
      end
      Helpers::Registry.register_function(:vite_react_refresh, refresh)
    end

    register
  end
end
