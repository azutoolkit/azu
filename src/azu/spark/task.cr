require "../pub_sub"

module Azu
  module Spark
    # Work a component runs beside itself, see `Socket#start`. It cannot be interrupted from outside: a long one asks
    # `stopped?` now and then, or says with `on_stop` how it is ended.
    class Task
      getter? stopped = false
      @on_stop : (->)? = nil

      # :nodoc:
      def initialize(&@deliver : Task, PubSub::Message ->)
      end

      # Delivers *payload* to the component's `handle_info`; nothing once the task was stopped.
      def send(payload : String, topic : String = SELF_TOPIC) : Nil
        @deliver.call(self, PubSub::Message.new(topic, payload)) unless stopped?
      end

      # The block runs when the task is stopped, at once if it was already. It must not wait for anything.
      def on_stop(&block : ->) : Nil
        @on_stop = block
        block.call if stopped?
      end

      def stop : Nil
        return if stopped?
        @stopped = true
        @on_stop.try(&.call)
      end
    end
  end
end
