module Azu
  module Dev
    # Who looks at this process from another machine, and until when. A dashboard page drawn with one leaves out every
    # tool that runs code, changes something or shows a value, and says on top that this is a live system. In edit mode the
    # tools of the kinds in *edit* are there: what they ask for has to be signed first.
    record RemoteView, app : String, environment : String, instance : String, person : String, ends_at : Time,
      edit : Array(String) = [] of String do
      # The tabs that are nothing but such a tool.
      WITHOUT = {"cql", "rest"}

      def shows?(tab : String) : Bool
        !WITHOUT.includes?(tab)
      end

      # Whether the person may ask for changes of this kind.
      def edits?(kind : String) : Bool
        edit.includes?(kind)
      end

      def minutes_left(now : Time = Clock.now) : Int32
        {(ends_at - now).total_minutes.ceil.to_i, 0}.max
      end
    end
  end
end
