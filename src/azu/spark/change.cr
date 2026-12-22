module Azu
  module Spark
    # Decides whether assigning *new* over *old* leaves a state or prop as it was, so that no render is needed.
    #
    # `==` cannot answer that for every type: an ORM compares two saved records by class and key, so a reloaded
    # list holding an edited record equals the stale one. Only what is certain counts as unchanged: plain values
    # equal by value, collections of them compared element by element, and any other object when it is the very
    # same object. Everything else renders again (HTML that comes out the same is never sent).
    module Change
      {% for plain in %w[Nil Bool Number Char String Symbol Enum Time Time::Span] %}
        def self.unchanged?(old : {{ plain.id }}, new) : Bool
          old == new
        end
      {% end %}

      def self.unchanged?(old : Array, new : Array) : Bool
        old.class == new.class && old.size == new.size &&
          old.each_with_index.all? { |item, index| unchanged?(item, new[index]) }
      end

      def self.unchanged?(old : Hash, new : Hash) : Bool
        old.size == new.size && old.all? { |key, value| new.has_key?(key) && unchanged?(value, new[key]?) }
      end

      def self.unchanged?(old : Tuple, new : Tuple) : Bool
        unchanged?(old.to_a, new.to_a)
      end

      def self.unchanged?(old : NamedTuple, new : NamedTuple) : Bool
        old.keys == new.keys && unchanged?(old.values.to_a, new.values.to_a)
      end

      def self.unchanged?(old : Reference, new : Reference) : Bool
        old.same?(new)
      end

      def self.unchanged?(old, new) : Bool
        false
      end
    end
  end
end
