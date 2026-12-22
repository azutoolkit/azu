module Azu
  module Vite
    # Vite's build manifest: source path => what the build wrote for it.
    class Manifest
      struct Chunk
        include JSON::Serializable

        getter file : String
        getter css : Array(String) = [] of String
        getter imports : Array(String) = [] of String
      end

      STYLE = /\.(css|scss|sass|less|styl|stylus|pcss|postcss)\z/i

      def self.style?(path : String) : Bool
        path.matches?(STYLE)
      end

      getter path : String

      def self.load(path : String) : Manifest
        new(Hash(String, Chunk).from_json(File.read(path)), path)
      rescue File::NotFoundError
        raise MissingEntry.new("No Vite manifest at #{path}: run the Vite build (`npm run build`), or start `vite` in development")
      rescue ex : JSON::ParseException
        raise Error.new("#{path} is not a Vite manifest: #{ex.message}")
      end

      def initialize(@chunks : Hash(String, Chunk), @path : String = "manifest.json")
      end

      def entry?(name : String) : Bool
        @chunks.has_key?(name.lstrip('/'))
      end

      # Style sheets first (the entry's and those of every chunk it imports), then the scripts, then
      # `modulepreload` links for the imported chunks.
      def tags(entries : Enumerable(String), base : String, nonce : String? = nil) : String
        styles = [] of String
        scripts = [] of String
        preloads = [] of String
        entries.each { |entry| collect(entry.lstrip('/'), styles, scripts, preloads) }
        preloads -= scripts

        lines = styles.uniq!.map { |file| Vite.stylesheet(base + file, nonce) }
        lines.concat(scripts.uniq!.map { |file| Vite.script(base + file, nonce) })
        lines.concat(preloads.uniq!.map { |file| %(<link rel="modulepreload" href="#{HTML.escape(base + file)}">) })
        lines.join('\n')
      end

      private def collect(entry : String, styles : Array(String), scripts : Array(String), preloads : Array(String)) : Nil
        chunk = @chunks[entry]? || raise MissingEntry.new("#{entry} is not in #{path}: add it to `build.rollupOptions.input` in the Vite configuration and build again")
        if Manifest.style?(chunk.file)
          styles << chunk.file
        else
          scripts << chunk.file
        end
        imported(chunk, Set(String).new).each do |name|
          dependency = @chunks[name]
          preloads << dependency.file
          styles.concat(dependency.css)
        end
        styles.concat(chunk.css)
      end

      private def imported(chunk : Chunk, seen : Set(String)) : Set(String)
        chunk.imports.each do |name|
          next unless @chunks.has_key?(name)
          imported(@chunks[name], seen) if seen.add?(name)
        end
        seen
      end
    end
  end
end
