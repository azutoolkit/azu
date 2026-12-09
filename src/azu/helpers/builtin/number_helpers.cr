module Azu
  module Helpers
    module Builtin
      # Number helpers for formatting numeric values.
      #
      # ## Example
      #
      # ```jinja
      # <p>Price: {{ product.price | currency("$") }}</p>
      # <p>Views: {{ post.views | number_with_delimiter }}</p>
      # <p>Discount: {{ discount | percentage(1) }}</p>
      # <p>Size: {{ file.size | filesize }}</p>
      # ```
      module NumberHelpers
        def self.register : Nil
          register_currency
          register_number_with_delimiter
          register_percentage
          register_filesize
          register_ordinal
          register_number_to_human
        end

        # The number a template value stands for: an integer stays one (no `.0`, no precision lost past 2^53),
        # a numeric string is read, and nil for anything that is no number (nil, "", "abc").
        private def self.number_of(value : Crinja::Value) : (Int64 | Float64)?
          case raw = value.raw
          when Int   then raw.to_i64.tap { |int| return if int == Int64::MIN } # no `abs`
          when Float then raw.to_f64
          when String
            raw.strip.to_i64? || raw.strip.to_f64?
          end
        rescue OverflowError
          nil
        end

        HUMAN_UNITS = [{"trillion", 1e12}, {"billion", 1e9}, {"million", 1e6}, {"thousand", 1e3}]

        # The unit and the value in it, rounded to *precision*. A value that rounds up to a thousand of its unit
        # moves to the next one: 999 950 is "1 million", not "1000 thousand".
        private def self.human_parts(number : Float64, precision : Int32) : {String, Float64}
          HUMAN_UNITS.each_with_index do |(unit, size), index|
            next if number < size && !(index + 1 < HUMAN_UNITS.size && (number / HUMAN_UNITS[index + 1][1]).round(precision) >= 1000)
            value = (number / size).round(precision)
            return {unit, value} if value >= 1
          end
          {"", number}
        end

        private def self.register_currency : Nil
          filter = Crinja.filter({
            symbol:    "$",
            precision: 2,
            delimiter: ",",
            separator: ".",
            format:    "%s%n",
          }, :currency) do
            number = number_of(target)
            if number.nil? || (number.is_a?(Float64) && !number.finite?)
              ""
            else
              symbol = arguments["symbol"].to_s
              precision = arguments["precision"].to_i
              delimiter = arguments["delimiter"].to_s
              separator = arguments["separator"].to_s
              format = arguments["format"].to_s

              formatted = Util.currency(number.abs, "", precision, delimiter, separator)

              # Apply format (%s = symbol, %n = number)
              result = format.gsub("%s", symbol).gsub("%n", formatted)

              # Handle negative numbers
              number < 0 ? "-#{result}" : result
            end
          end
          Registry.register_filter(:currency, filter)
        end

        private def self.register_number_with_delimiter : Nil
          filter = Crinja.filter({
            delimiter: ",",
            separator: ".",
          }, :number_with_delimiter) do
            number = number_of(target)
            if number.nil? || (number.is_a?(Float64) && !number.finite?)
              ""
            else
              delimiter = arguments["delimiter"].to_s
              separator = arguments["separator"].to_s

              Util.number_with_delimiter(number, delimiter, separator)
            end
          end
          Registry.register_filter(:number_with_delimiter, filter)
        end

        private def self.register_percentage : Nil
          filter = Crinja.filter({
            precision: 0,
            format:    "%n%",
          }, :percentage) do
            number = number_of(target).try(&.to_f64)
            if number.nil? || !number.finite?
              ""
            else
              precision = arguments["precision"].to_i
              format = arguments["format"].to_s

              value = (number * 100).round(precision)
              formatted = if precision > 0
                            "%.#{precision}f" % value
                          else
                            "%.0f" % value
                          end

              format.gsub("%n", formatted)
            end
          end
          Registry.register_filter(:percentage, filter)
        end

        private def self.register_filesize : Nil
          filter = Crinja.filter({
            precision: 1,
            binary:    false,
          }, :filesize) do
            bytes = (target.to_i rescue 0).to_i64
            precision = arguments["precision"].to_i
            # Note: binary parameter reserved for future use (binary vs decimal units)

            Util.filesize(bytes, precision)
          end
          Registry.register_filter(:filesize, filter)
        end

        private def self.register_ordinal : Nil
          filter = Crinja.filter(:ordinal) do
            number = target.to_i rescue 0

            suffix = case number.abs % 100
                     when 11, 12, 13
                       "th"
                     else
                       case number.abs % 10
                       when 1 then "st"
                       when 2 then "nd"
                       when 3 then "rd"
                       else        "th"
                       end
                     end

            "#{number}#{suffix}"
          end
          Registry.register_filter(:ordinal, filter)
        end

        private def self.register_number_to_human : Nil
          filter = Crinja.filter({
            precision: 1,
            units:     nil,
          }, :number_to_human) do
            number = number_of(target).try(&.to_f64)
            if number.nil? || !number.finite?
              ""
            else
              precision = arguments["precision"].to_i

              unit, value = human_parts(number.abs, precision)

              formatted = if precision > 0 && unit != ""
                            "%.#{precision}f" % value
                          else
                            "%.0f" % value
                          end

              # Remove trailing zeros
              if formatted.includes?(".")
                formatted = formatted.rstrip('0').rstrip('.')
              end

              result = unit.empty? ? formatted : "#{formatted} #{unit}"
              number < 0 ? "-#{result}" : result
            end
          end
          Registry.register_filter(:number_to_human, filter)
        end
      end
    end
  end
end
