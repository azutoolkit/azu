module Azu
  # :nodoc:
  # A byte range (RFC 9110, section 14) resolved against the size of the file it applies to.
  record ByteRange, first : Int64, last : Int64 do
    # A single byte range: `bytes=first-last`, `bytes=first-` or `bytes=-suffix`
    HEADER = /\Abytes=(\d*)-(\d*)\z/

    # nil means the header is not a single, well-formed byte range (another unit, several
    # ranges, reversed bounds), which a server may ignore. An end past the file is clamped to
    # its last byte; a range that starts past it comes back unsatisfiable.
    def self.parse(header : String, size : Int64) : ByteRange?
      return unless match = HEADER.match(header.strip)
      from, to = match[1], match[2]

      if from.empty?
        return if to.empty?
        suffix = to.to_i64? || size
        return new(Math.max(size - suffix, 0_i64), size - 1)
      end

      first = from.to_i64? || return
      requested_last = to.to_i64? || Int64::MAX
      return if requested_last < first

      new(first, Math.min(requested_last, size - 1))
    end

    def length : Int64
      last - first + 1
    end

    def satisfiable? : Bool
      length > 0
    end
  end
end
