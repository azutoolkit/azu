require "../../redis"

module Azu
  module Mailbox
    # Remembers which mail a signed token came with. A signature that leaves the mail out would otherwise let who saw one
    # request send any mail with it. The same mail may come again: the provider may not have heard the answer.
    abstract class Replays
      # Longer than a token passes, whichever side its clock is off to.
      KEEP = 10.minutes

      # Whether *token* is new, or came with the same *mail* before.
      abstract def fresh?(token : String, mail : String) : Bool

      # For an app of one process.
      class Memory < Replays
        @used = {} of String => {String, Time}
        @lock = Mutex.new

        def fresh?(token : String, mail : String) : Bool
          now = Clock.now
          @lock.synchronize do
            # The oldest come first
            while (oldest = @used.first_value?) && oldest[1] <= now
              @used.shift
            end
            (@used[token] ||= {mail, now + KEEP})[0] == mail
          end
        end

        def size : Int32
          @lock.synchronize { @used.size }
        end
      end

      # For an app of several processes. Without Redis nothing passes, and the provider sends the mail again.
      class Redis < Replays
        def initialize(@client : Azu::Redis::Client)
        end

        def fresh?(token : String, mail : String) : Bool
          key = @client.key("azu:mailbox:token:#{token}")
          @client.run("mailbox-token") do |redis|
            redis.set(key, mail, ex: KEEP.total_seconds.to_i, nx: true)
            redis.get(key) == mail
          end
        end
      end
    end
  end
end
