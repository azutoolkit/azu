require "../../spec_helper"

module TaskSpec
  class Page < Azu::Spark::Component
    state said : String = ""
    getter tasks = [] of Azu::Spark::Task
    getter gate = ::Channel(Nil).new

    event def go(word : String, name : String = "work") : Nil
      gate = @gate
      tasks << socket.start(name) do |task|
        task.send("#{word} started")
        gate.receive?
        task.send("#{word} finished")
      end
    end

    event def fail : Nil
      socket.start("fail") { raise "no" }
    end

    def handle_info(message : Azu::PubSub::Message, socket : Azu::Spark::Socket) : Nil
      self.said += "#{message.payload}. "
    end

    def render
      span said
    end
  end
end

describe Azu::Spark::Task do
  it "delivers to handle_info" do
    Azu::Spark::Testing.mount(TaskSpec::Page) do |view|
      view.trigger("go", word: "A").settle(10.milliseconds)
      view.component.gate.close
      view.settle(10.milliseconds)
      view.component.said.should eq "A started. A finished. "
      view.component.tasks.first.stopped?.should be_false
    end
  end

  it "is replaced by the next one of its name; what it had sent and was not delivered is dropped" do
    Azu::Spark::Testing.mount(TaskSpec::Page) do |view|
      view.trigger("go", word: "A")
      sleep 10.milliseconds # sent, not delivered
      view.trigger("go", word: "B").trigger("go", word: "C", name: "other")
      view.component.tasks.map(&.stopped?).should eq [true, false, false]
      view.component.gate.close
      view.settle(10.milliseconds)
      view.component.said.should_not contain "A"
      view.component.said.should contain "B finished"
      view.component.said.should contain "C finished"
    end
  end

  it "stops with the component and tells the work" do
    told = 0
    task = nil
    Azu::Spark::Testing.mount(TaskSpec::Page) do |view|
      view.trigger("go", word: "A")
      task = view.component.tasks.first
      task.try(&.on_stop { told += 1 })
    end
    {task.try(&.stopped?), told}.should eq({true, 1})
    task.try(&.on_stop { told += 1 }) # it has stopped already
    task.try(&.stop)
    told.should eq 2
  end

  it "survives an error, and runs nothing without a connection" do
    Azu::Spark::Testing.mount(TaskSpec::Page) { |view| view.trigger("fail").settle(10.milliseconds); view.html.should contain "<span>" }
    ran = false
    Azu::Spark::Socket.detached.start("x") { ran = true }.stopped?.should be_true
    sleep 5.milliseconds
    ran.should be_false
  end

  it "is refused past the limit, and leaves the running one alone" do
    Azu::Spark::Testing.mount(TaskSpec::Page) do |view|
      Azu::Spark::MAX_TIMERS.times { |i| view.trigger("go", word: "A", name: "n#{i}") }
      view.trigger("go", word: "B", name: "n0")
      view.component.tasks.map(&.stopped?).should eq [false] * Azu::Spark::MAX_TIMERS + [true]
      view.component.gate.close
      view.settle(10.milliseconds)
      view.trigger("go", word: "C", name: "n0")
      view.component.tasks.last.stopped?.should be_false
    end
  end
end
