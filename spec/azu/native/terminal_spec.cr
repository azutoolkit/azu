require "../../spec_helper"
require "../../../src/azu/native/testing"

# Collects what *terminal* prints until it holds *text*, for five seconds at most.
private def read_until(terminal, text : String) : String
  seen = ::Channel(String).new(1)
  spawn do
    all = IO::Memory.new
    terminal.each_output { |bytes| all.write(bytes); break if all.to_s.includes?(text) }
    seen.send(all.to_s)
  end
  select
  when all = seen.receive
    all.includes?(text) ? all : fail "the terminal ended with #{all.inspect}, without #{text.inspect}"
  when timeout(5.seconds)
    fail "the terminal never printed #{text.inspect}"
  end
end

private def shell(script : String, **options) : Azu::Native::Terminal
  Azu::Native::Terminal.new("/bin/bash", ["-c", script], **options)
end

private def with_env(values : Hash(String, String), &) : Nil
  before = values.keys.to_h { |name| {name, ENV[name]?} }
  values.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try &.each { |name, value| ENV[name] = value }
end

# The children of *pid*, with their state. The `ps` of Linux and macOS have these options in common.
private def children(pid) : Array({Int64, String})
  `ps -A -o ppid=,pid=,stat=`.lines.map(&.split).select { |row| row[0] == pid.to_s }.map { |row| {row[1].to_i64, row[2]} }
end

# A program that has ended counts as gone, also where nobody collects it: the first process of CI's containers does not.
private def exists?(pid) : Bool
  state = `ps -o stat= -p #{pid}`.strip
  !state.empty? && !state.starts_with?('Z')
end

# How *terminal*'s program ended. The rest of its output is read: on macOS a program is not gone before that.
private def ending(terminal) : Process::Status
  ended = ::Channel(Process::Status).new(1)
  spawn { terminal.each_output { } }
  spawn { ended.send(terminal.wait) }
  select
  when status = ended.receive
    status
  when timeout(5.seconds)
    fail "the terminal's program did not end"
  end
end

private def eventually(& : -> Bool) : Nil
  100.times { return if yield; sleep 50.milliseconds }
  fail "it did not happen in five seconds"
end

describe Azu::Native::Terminal do
  around_each { |example| Azu::Native.fake { example.run } }

  it "gives the program a terminal of its own, of the size asked for" do
    terminal = shell("test -t 0 && test -t 1 && stty size; echo $TERM; pwd; ps -o tty= -p $$", directory: "/", columns: 101, rows: 33)
    all = read_until(terminal, "xterm-256color\r\n/\r\n")
    all.should start_with "33 101\r\n"
    ending(terminal).exit_code.should eq 0
  end

  it "passes typing on, and reports how the program ended" do
    terminal = shell("read line; echo got $line; exit 7")
    terminal.write("hello\r")
    read_until(terminal, "got hello")
    ending(terminal).exit_code.should eq 7
    terminal.ended?.should be_true
    terminal.write("too late")
  end

  it "keeps the last output of a program that has ended" do
    terminal = shell("echo last")
    sleep 300.milliseconds
    read_until(terminal, "last")
  end

  it "tells the program about a new size" do
    terminal = shell("trap 'stty size; exit' WINCH; echo up; while :; do sleep 0.05; done")
    read_until(terminal, "up")
    terminal.resize(132, 50)
    read_until(terminal, "50 132")
    expect_raises(ArgumentError) { terminal.resize(0, 50) }
  end

  it "sends Ctrl-C to the running command" do
    terminal = shell("trap 'echo stopped; exit 3' INT; echo up; while :; do sleep 0.05; done")
    read_until(terminal, "up")
    terminal.write("\u{3}")
    ending(terminal).exit_code.should eq 3
  end

  it "ends everything that runs in it when it is closed, also what ignores being told" do
    terminal = shell("trap '' HUP; sleep 1000 & echo child $!.; wait; sleep 1000")
    child = read_until(terminal, ".").match!(/child (\d+)\./)[1].to_i64
    exists?(child).should be_true
    terminal.close
    terminal.close
    ending(terminal).exit_signal?.should eq Signal::KILL
    eventually { !exists?(child) }
    terminal.resize(80, 24)
  end

  it "ends the command a shell with job control is running" do
    terminal = shell("set -m; sleep 1000; true")
    group = nil
    eventually do
      group = children(terminal.pid).first?.try(&.first)
      !group.nil?
    end
    terminal.close
    eventually { !exists?(group.not_nil!) }
  end

  it "closes when its program ends, although something in the background still has it" do
    terminal = shell("(trap '' HUP; sleep 1000) & echo $!. ; exit 0")
    child = read_until(terminal, ".").to_i64(strict: false)
    ended = ::Channel(Nil).new
    spawn { terminal.each_output { }; ended.send(nil) }
    select
    when ended.receive
    when timeout(5.seconds)
      fail "it stayed open"
    end
    Process.signal(Signal::KILL, child) if exists?(child)
  end

  it "leaves no ended program behind" do
    terminals = Array.new(10) { shell("exit 0") }
    terminals.each { |terminal| ending(terminal) }
    children(Process.pid).count { |_, state| state.starts_with?('Z') }.should eq 0
  end

  it "shows the program none of the app's own files" do
    list = "ls /dev/fd | tr '\\n' ' '; echo done."
    # what the app was started with goes to every program; CI's macOS machines have such files
    inherited = IO::Memory.new
    Process.run("/bin/bash", ["-c", list], input: Process::Redirect::Close, output: inherited, error: Process::Redirect::Close)
    files = Array.new(20) { File.open(__FILE__) }
    terminal = shell(list)
    read_until(terminal, "done.").split.should eq inherited.to_s.split
    files.each(&.close)
  end

  it "says what cannot be started" do
    expect_raises(Azu::Native::Failed, /no-such-program was not found/) { Azu::Native::Terminal.new("no-such-program") }
    expect_raises(Azu::Native::Failed, %r{/no-such-folder}) { shell("true", directory: "/no-such-folder") }
    expect_raises(ArgumentError, /cells/) { shell("true", columns: 5000) }
  end

  it "hides the app's own variables" do
    with_env({"AZU_NATIVE_SOCKET" => "/s", "SHOWN" => "yes"}) do
      terminal = shell("echo [$AZU_NATIVE_SOCKET][$SHOWN][$GIVEN].", env: {"GIVEN" => "too"})
      read_until(terminal, ".").should contain "[][yes][too]"
    end
  end
end

describe "Azu::Native::Terminal without the desktop shell" do
  it "is refused" do
    expect_raises(Azu::Native::Unsupported, /desktop shell/) { Azu::Native::Terminal.new }
  end
end
