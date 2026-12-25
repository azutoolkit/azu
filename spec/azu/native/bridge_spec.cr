require "../../spec_helper"
require "../../../src/azu/native/testing"

describe Azu::Native do
  it "answers a call" do
    Azu::Native.fake do |shell|
      shell.answer("sum") { |given| given["a"].as_i + given["b"].as_i }
      Azu::Native.call("sum", {a: 2, b: 3}).as_i.should eq 5
      shell.calls.map(&.name).should eq ["sum"]
    end
  end

  it "gives each of many calls its own answer, whatever their order" do
    Azu::Native.fake do |shell|
      shell.answer("slow") { |given| sleep((20 - given["n"].as_i).milliseconds); given["n"].as_i }
      answers = ::Channel({Int32, Int32}).new(20)
      20.times { |number| spawn { answers.send({number, Azu::Native.call("slow", {n: number}).as_i}) } }
      20.times.map { answers.receive }.each { |number, answer| answer.should eq number }
    end
  end

  it "says what failed" do
    Azu::Native.fake do |shell|
      shell.fail("fails", "no such file")
      expect_raises(Azu::Native::Failed, "no such file") { Azu::Native.call("fails") }
      expect_raises(Azu::Native::Unsupported) { Azu::Native.call("unknown") }
    end
  end

  it "is unsupported without a shell" do
    expect_raises(Azu::Native::Unsupported, /without one/) { Azu::Native.call("dialog.open") }
  end

  it "stops waiting for a shell that does not answer, and drops the late answer" do
    Azu::Native.fake do |shell|
      late = ::Channel(Nil).new
      shell.answer("late") { late.receive }
      shell.answer("next") { "next" }
      expect_raises(Azu::Native::TimeoutError, /late/) { Azu::Native.call("late", timeout: 20.milliseconds) }
      late.send(nil)
      Azu::Native.call("next").as_s.should eq "next"
    end
  end

  it "fails the calls in flight when the shell ends" do
    Azu::Native.fake do |shell|
      shell.answer("dialog") { shell.close; sleep 1.second }
      expect_raises(Azu::Native::Disconnected) { Azu::Native.call("dialog", timeout: nil) }
      expect_raises(Azu::Native::Disconnected) { Azu::Native.call("dialog") }
    end
  end

  it "passes events on, also after a listener failed" do
    Azu::Native.fake do |shell|
      got = ::Channel(String).new(2)
      Azu::Native.on("menu") { raise "a bug in the app" }
      Azu::Native.on("menu") { |data| got.send(data["id"].as_s) }
      shell.emit("menu", {id: "new"})
      got.receive.should eq "new"
      shell.emit("menu", {id: "open"})
      got.receive.should eq "open"
    end
  end
end
