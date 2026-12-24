# What a check found, for both programs of the live check. No key ever goes through here.
module Live
  class Failed < Exception
  end

  # What a check needs is not there: it is reported as not checked, never as passed.
  class Skipped < Exception
  end

  # The run cannot go on: the key was refused, or the provider is out of reach.
  class Stop < Exception
  end

  # One attempt at a check. `must` is about azu, and one failure is a failure. `hope` is about what the model chose to say
  # or do, and the check may be tried again.
  class Attempt
    getter notes = [] of String
    getter hopes = [] of String

    def must(what : String, ok : Bool, got = nil) : Nil
      raise Failed.new(got.nil? ? what : "#{what} (got #{got.inspect[0, 300]})") unless ok
    end

    def hope(what : String, ok : Bool, got = nil) : Nil
      @hopes << (got.nil? ? what : "#{what} (got #{got.inspect[0, 300]})") unless ok
    end

    def note(text : String) : Nil
      @notes << text
    end
  end

  class_getter counts = Hash(String, Int32).new(0)

  # Up to *tries* attempts, until one goes as hoped. A broken `must` or an error ends the check at once.
  def self.check(name : String, tries : Int32 = 1, & : Attempt ->) : Nil
    misses = [] of String
    tries.times do |index|
      attempt = Attempt.new
      begin
        yield attempt
      rescue ex : Stop
        raise ex
      rescue ex : Skipped
        return tell("SKIP", name, ["not checked: #{ex.message}"])
      rescue ex : Failed
        return tell("FAIL", name, ["wrong: #{ex.message}"] + misses + attempt.notes)
      rescue ex
        return tell("FAIL", name, ["#{ex.class}: #{ex.message}", "at #{ex.backtrace?.try(&.find(&.includes?("live/")))}"] + misses + attempt.notes)
      end
      return tell("PASS", name, attempt.notes + misses, index > 0 ? " (attempt #{index + 1} of #{tries})" : "") if attempt.hopes.empty?
      attempt.hopes.each { |hope| misses << "attempt #{index + 1}, not as hoped: #{hope}" }
      misses.concat(attempt.notes.map { |note| "attempt #{index + 1}: #{note}" })
    end
    tell("FAIL", name, misses, " (0 of #{tries} attempts)")
  end

  def self.tell(result : String, name : String, lines : Array(String), extra = "") : Nil
    counts[result] += 1
    puts "#{result}  #{name}#{extra}"
    lines.each { |line| puts "        #{line.gsub('\n', ' ')}" }
    STDOUT.flush
  end

  # Prints the sum and ends the program: 0 when everything that was checked passed.
  def self.finish(title : String) : NoReturn
    puts "#{title}: #{counts["PASS"]} passed, #{counts["FAIL"]} failed, #{counts["SKIP"]} not checked"
    exit counts["FAIL"] == 0 && counts["PASS"] > 0 ? 0 : 1
  end
end
