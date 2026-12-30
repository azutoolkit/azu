require "../spec_helper"

module AppTasksFacade
  include Azu

  # What an app made with `include Azu` may have of its own beside its tasks.
  module Tasks
  end

  task "spec:facade", "Defined in the app's module", args: ["who"] do |task|
    task.puts "hello #{task["who"]? || "world"}"
  end
end

private def tasks(&) : Azu::AppTasks
  Azu::AppTasks.new.tap { |registry| with registry yield registry }
end

private def output_of(registry : Azu::AppTasks, name : String, arguments = [] of String) : String
  String.build { |io| registry.run(name, arguments, io) }
end

private def call(app : Azu::App, args = [] of String) : {Int32, String, String}
  output, errors = IO::Memory.new, IO::Memory.new
  {Azu::AppTasks.main(args, app, output, errors), output.to_s, errors.to_s}
end

describe Azu::AppTasks do
  it "defines a task in the app's module" do
    output_of(Azu::App.default.tasks, "spec:facade", ["Ada"]).should eq "hello Ada\n"
    output_of(Azu::App.default.tasks, "spec:facade").should eq "hello world\n"
  end

  it "keeps the tasks of two apps apart" do
    one, two = Azu::App.new, Azu::App.new
    one.tasks.define("only:one") { }
    two.tasks["only:one"]?.should be_nil
  end

  it "takes arguments in order or by name" do
    registry = tasks &.define("add", args: ["a", "b"]) { |task| task.print "#{task["a"]?}|#{task["b"]?}" }
    output_of(registry, "add", ["1", "2"]).should eq "1|2"
    output_of(registry, "add", ["b=2", "1"]).should eq "1|2"
    output_of(registry, "add", ["c=3"]).should eq "c=3|" # no argument c: the text is a's value
    output_of(registry, "add", ["a=x=y"]).should eq "x=y|"
  end

  it "refuses arguments the task does not take, before it runs anything" do
    ran = false
    registry = tasks do |all|
      all.define("needed") { ran = true }
      all.define("one", args: ["a"], needs: ["needed"]) { ran = true }
    end
    expect_raises(Azu::AppTasks::Misused, %(one takes a (got "2"))) { registry.run("one", ["1", "2"]) }
    expect_raises(Azu::AppTasks::Misused, "got its argument a twice") { registry.run("one", ["a=1", "a=2"]) }
    expect_raises(Azu::AppTasks::Misused, "needed takes no arguments") { registry.run("needed", ["1"]) }
    ran.should be_false
  end

  it "asks for an argument that is missing, and for one that is not declared" do
    registry = tasks do |all|
      all.define("missing", args: ["a"]) { |task| task["a"] }
      all.define("undeclared") { |task| task["b"]? }
    end
    expect_raises(Azu::AppTasks::Misused, "needs its argument a") { registry.run("missing") }
    expect_raises(ArgumentError, "has no argument") { registry.run("undeclared") }
  end

  it "runs what a task needs first, and each task once" do
    registry = tasks do |all|
      all.define("a") { |task| task.print "a" }
      all.define("b", needs: ["a"]) { |task| task.print "b" }
      all.define("c", needs: ["a", "b"]) { |task| task.invoke("a"); task.print "c" }
    end
    output_of(registry, "c").should eq "abc"
    output_of(registry, "c").should eq "abc"
  end

  it "names the tasks that need each other in a circle" do
    registry = tasks do |all|
      all.define("a", needs: ["b"]) { }
      all.define("b", needs: ["a"]) { }
    end
    expect_raises(Azu::AppTasks::Misused, "a -> b -> a") { registry.run("a") }
  end

  it "refuses a taken name and one that is no name" do
    registry = tasks &.define("a:b") { }
    expect_raises(ArgumentError, "already defined") { registry.define("a:b") { } }
    ["", " ", "a b", ":a", "a:", "a\nb"].each do |name|
      expect_raises(ArgumentError, "needs a name") { registry.define(name) { } }
    end
  end

  describe ".main" do
    app = Azu::App.new
    app.tasks.define("users:seed", "Create users", args: ["count"]) { |task| task.puts "#{task["count"]} in #{Azu.current_config.same?(app.config)}" }
    app.tasks.define("broken", "Always fails") { raise "no data" }

    it "runs a task under the app's configuration" do
      call(app, ["users:seed", "3"]).should eq({0, "3 in true\n", ""})
    end

    it "answers 2 for a wrong call and 1 for a task that raised" do
      call(app, ["users:sed"]).should eq({2, "", "No task is named \"users:sed\", did you mean users:seed?\n"})
      call(app, ["users:seed"])[0].should eq 2
      code, _, errors = call(app, ["broken"])
      code.should eq 1
      errors.should contain "broken failed: no data"
    end

    it "lists the tasks" do
      call(app).should eq({0, "broken              Always fails\nusers:seed [count]  Create users\n", ""})
      JSON.parse(call(app, ["--json"])[1])["tasks"][1].should eq JSON.parse(%({"name":"users:seed","description":"Create users","arguments":["count"],"needs":[]}))
      call(Azu::App.new)[1].should contain "No tasks"
    end

    # The specs load azu/dev too, whose requires would hide one that is missing here.
    it "compiles in an app that loads azu only" do
      output = IO::Memory.new
      code = "require \"./src/azu\"\nexit Azu::AppTasks.main(ARGV)"
      status = Process.run("crystal", ["build", "--no-codegen", "--no-color", "--stdin-filename", "app_tasks_check.cr"], input: IO::Memory.new(code), output: output, error: output)
      status.success?.should be_true, output.to_s
    end
  end
end
