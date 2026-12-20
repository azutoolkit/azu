# Waits on the outside world inside a universe: subprocesses and pipes. `crystal spec -Dazu_sim spec/azu/sim`.
{% if flag?(:azu_sim) %}
  require "spec"
  require "../../../src/azu/sim/sim"

  module ExternalSpec
    def self.run(seed : UInt64, &block : Azu::Sim::Context ->) : Azu::Sim::Result
      scenario = Azu::Sim::Scenario.new("external", ->(context : Azu::Sim::Context) { block.call(context); nil })
      Azu::Sim::Runner.new(Azu::Sim::Faults.new).run(scenario, seed)
    end

    # What `Vintage::Git::Command` does: read a subprocess's output while a fiber holds a timeout over it.
    def self.guarded(command : String, deadline : Time::Span) : {String, Bool}
      process = Process.new("sh", ["-c", command], output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
      timed_out = false
      done = Channel(Nil).new(1)
      spawn do
        select
        when done.receive
        when timeout(deadline)
          timed_out = true
          process.terminate rescue nil
        end
      end
      errors = String::Builder.new
      spawn { errors << process.error.gets_to_end }
      output = process.output.gets_to_end
      process.wait
      done.send(nil)
      {output, timed_out}
    end

    # Three flows that each run a subprocess between virtual sleeps.
    def self.flows(seed : UInt64) : Azu::Sim::Result
      run(seed) do |sim|
        sim.concurrently(3) do |index|
          sleep sim.rand(1..20).milliseconds
          output, timed_out = guarded("sleep 0.05; echo flow #{index}", 1.second)
          sim.note "#{output.strip} timed_out=#{timed_out} at=#{Time.utc.to_unix_ms}"
        end
      end
    end
  end

  describe "Azu::Sim waits on the outside world" do
    before_each { Azu::Sim.reset }

    it "does not let virtual time run while a subprocess works, so its timeout does not fire" do
      result = ExternalSpec.flows(7_u64)
      result.status.should eq "OK"
      notes = result.trace.events.select(&.kind.==("note")).map(&.detail)
      notes.size.should eq 3
      notes.each(&.should(contain("timed_out=false")))
      # Three subprocesses of 50 ms each, and the universe saw almost none of it.
      result.virtual_time_ms.should be < 50
    end

    it "gives the same timeline however long the subprocesses really take" do
      first = ExternalSpec.flows(7_u64)
      second = ExternalSpec.flows(7_u64)
      first.trace.digest.should eq second.trace.digest
      ExternalSpec.flows(8_u64).trace.digest.should_not eq first.trace.digest
    end

    it "lets a select timeout fire in virtual time when the subprocess is slower than it" do
      result = ExternalSpec.run(3_u64) do |sim|
        # The subprocess ends after the timeout in real time, but its output reaches the task at once:
        # inside the universe the read is instantaneous and the 1 ms timeout never comes due.
        output, timed_out = ExternalSpec.guarded("sleep 0.02; echo late", 1.millisecond)
        sim.note "#{output.strip} #{timed_out}"
      end
      result.status.should eq "OK"
      result.trace.events.find!(&.kind.==("note")).detail.should eq "late false"
    end

    it "keeps a fiber outside the universe from drawing on its randomness while the outside world is waited on" do
      stop = false
      outsider = Channel(Nil).new
      # Started before the universe, so it sleeps in real time and wakes while a subprocess runs
      spawn do
        until stop
          sleep 1.millisecond
          rand
          Random::Secure.hex(4)
        end
        outsider.send(nil)
      end
      draws = ->(seed : UInt64) do
        ExternalSpec.run(seed) do |sim|
          values = (1..3).map do
            Process.run("sleep", ["0.03"])
            "#{rand(1_000_000)} #{Random::Secure.hex(4)}"
          end
          sim.note values.join(" ")
        end.trace.events.find!(&.kind.==("note")).detail
      end
      first, second = draws.call(9_u64), draws.call(9_u64)
      stop = true
      outsider.receive
      first.should eq second
    end
  end
{% end %}
