module Azu
  module Mailbox
    # :nodoc:
    # The named fields of a form, byte for byte: a raw mail need not be UTF-8, which `Params` insists on. The others are
    # passed over.
    module Form
      def self.read(body : IO, content_type : String?, names : Enumerable(String), limit : Int64) : Hash(String, String)?
        media = MIME::MediaType.parse?(content_type.to_s)
        case media.try(&.media_type)
        when "multipart/form-data"               then parts(body, media.try(&.["boundary"]?), names, limit)
        when "application/x-www-form-urlencoded" then pairs(body, names)
        end
      rescue HTTP::FormData::Error | MIME::Multipart::Error
        nil
      end

      private def self.parts(body : IO, boundary : String?, names : Enumerable(String), limit : Int64) : Hash(String, String)?
        return unless boundary
        fields = {} of String => String
        HTTP::FormData.parse(body, boundary) do |part|
          next unless names.includes?(part.name)
          content = String.build { |io| IO.copy(part.body, io, limit + 1) }
          raise TooLarge.new("The field #{part.name} is too large") if content.bytesize > limit
          fields[part.name] ||= content
        end
        fields
      end

      private def self.pairs(body : IO, names : Enumerable(String)) : Hash(String, String)
        fields = {} of String => String
        URI::Params.parse(body.gets_to_end) { |name, value| fields[name] ||= value if names.includes?(name) }
        fields
      end
    end
  end
end
