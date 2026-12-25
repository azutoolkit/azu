require "../../spec_helper"
require "../../../src/azu/native/testing"

private def soon(channel : ::Channel(T)) : T forall T
  select
  when value = channel.receive
    value
  when timeout(5.seconds)
    fail "nothing came"
  end
end

describe "the native features" do
  it "asks for files" do
    Azu::Native.fake do |shell|
      shell.answer("dialog.open") { ["/home/ada/a.png", "/home/ada/b.png"] }
      shell.answer("dialog.folder") { [] of String }
      shell.answer("dialog.save") { "/home/ada/notes.csv" }
      Azu::Native::Dialog.open("Pictures", multiple: true, types: {"Pictures" => ["png"]}).should eq [Path["/home/ada/a.png"], Path["/home/ada/b.png"]]
      Azu::Native::Dialog.folder.should be_nil
      Azu::Native::Dialog.save("Export", name: "notes.csv", directory: Path["/home/ada"]).should eq Path["/home/ada/notes.csv"]
      shell.calls[0].arguments.should eq({"title" => "Pictures", "multiple" => true, "directory" => nil, "types" => {"Pictures" => ["png"]}})
      shell.calls[2].arguments["directory"].should eq "/home/ada"
      shell.answer("dialog.save") { nil }
      Azu::Native::Dialog.save.should be_nil
    end
  end

  it "asks questions, and takes no answer for a no" do
    Azu::Native.fake do |shell|
      shell.answer("dialog.message") { |given| given["ok"].as_s? == "Delete" }
      Azu::Native::Dialog.confirm("Delete it?", ok: "Delete").should be_true
      Azu::Native::Dialog.confirm("Delete it?").should be_false
      Azu::Native::Dialog.message("Done")
      shell.calls.last.arguments["ok"].raw.should be_nil
      shell.calls.last.arguments["kind"].should eq "info"
    end
  end

  it "shows notifications" do
    Azu::Native.fake do |shell|
      shell.answer("notify") { nil }
      Azu::Native.notify("Build finished", "12 tests passed")
      shell.calls.first.arguments.should eq({"title" => "Build finished", "body" => "12 tests passed"})
    end
  end

  it "sets a menu and calls the clicked entry" do
    Azu::Native.fake do |shell|
      shell.answer("menu.set") { nil }
      clicked = ::Channel(String).new(1)
      Azu::Native.menu do |bar|
        bar.submenu "File" do |file|
          file.item("New", keys: "CmdOrCtrl+N") { clicked.send("new") }
          file.item("Autosave", checked: true) { clicked.send("autosave") }
          file.separator
          file.role :quit
        end
        bar.submenu("Edit", &.roles(:copy, :select_all))
      end
      file, edit = shell.calls.first.arguments["items"].as_a
      file["items"].as_a.map { |item| item["role"]?.try(&.as_s?) || item["text"].as_s }.should eq ["New", "Autosave", "separator", "quit"]
      file["items"][0]["keys"].should eq "CmdOrCtrl+N"
      file["items"][1]["checked"].should eq true
      edit["items"].as_a.map(&.["role"]).should eq ["copy", "select_all"]

      shell.emit("menu", {id: file["items"][1]["id"].as_s})
      soon(clicked).should eq "autosave"
      shell.emit("menu", {id: file["items"][0]["id"].as_s})
      soon(clicked).should eq "new"
      shell.emit("menu", {id: "gone"})
    end
  end

  it "keeps the entries of the tray apart from those of the menu" do
    Azu::Native.fake do |shell|
      shell.answer("menu.set") { nil }
      shell.answer("tray.set") { nil }
      shell.answer("tray.remove") { nil }
      clicked = ::Channel(String).new(1)
      Azu::Native.menu(&.item("One") { clicked.send("menu") })
      Azu::Native.tray("Notes", &.item("One") { clicked.send("tray") })
      shell.calls.last.arguments["tooltip"].should eq "Notes"
      shell.emit("tray", {id: "item-1"})
      soon(clicked).should eq "tray"
      shell.emit("menu", {id: "item-1"})
      soon(clicked).should eq "menu"
      Azu::Native.remove_tray
    end
  end

  it "keeps the menu it had when the new one is refused" do
    Azu::Native.fake do |shell|
      shell.answer("menu.set") { nil }
      clicked = ::Channel(String).new(1)
      Azu::Native.menu(&.item("Old") { clicked.send("old") })
      shell.fail("menu.set", "no")
      expect_raises(Azu::Native::Failed) { Azu::Native.menu(&.item("New") { clicked.send("new") }) }
      shell.emit("menu", {id: "item-1"})
      soon(clicked).should eq "old"
    end
  end

  it "calls a shortcut until it is removed" do
    Azu::Native.fake do |shell|
      shell.answer("shortcut.set") { nil }
      shell.answer("shortcut.remove") { nil }
      pressed = ::Channel(Nil).new(1)
      Azu::Native.shortcut("CmdOrCtrl+Shift+N") { pressed.send(nil) }
      shell.emit("shortcut", {keys: "CmdOrCtrl+Shift+N"})
      soon(pressed)
      Azu::Native.remove_shortcut("CmdOrCtrl+Shift+N")
      shell.emit("shortcut", {keys: "CmdOrCtrl+Shift+N"})
      sleep 20.milliseconds
      select
      when pressed.receive
        fail "it is still called"
      else
      end
    end
  end

  it "opens only the app's own pages" do
    Azu::Native.fake do |shell|
      shell.answer("window.visit") { nil }
      Azu::Native::Window.visit("/notes/new")
      expect_raises(ArgumentError) { Azu::Native::Window.visit("//example.com") }
      expect_raises(ArgumentError) { Azu::Native::Window.visit("https://example.com") }
      shell.calls.size.should eq 1
    end
  end

  it "keeps secrets in the keychain, and names no value when that fails" do
    Azu::Native.fake do |shell|
      kept = {} of String => String
      shell.answer("keychain.set") { |given| kept[given["name"].as_s] = given["value"].as_s; nil }
      shell.answer("keychain.get") { |given| kept[given["name"].as_s]? }
      shell.answer("keychain.delete") { |given| kept.delete(given["name"].as_s); nil }
      Azu::Native::Keychain.get("ai-key").should be_nil
      Azu::Native::Keychain.set("ai-key", "hunter2")
      Azu::Native::Keychain.get("ai-key").should eq "hunter2"
      Azu::Native::Keychain.delete("ai-key")
      Azu::Native::Keychain.get("ai-key").should be_nil
      expect_raises(ArgumentError) { Azu::Native::Keychain.get(" ") }
      shell.fail("keychain.set", "There is no keychain service")
      error = expect_raises(Azu::Native::Failed) { Azu::Native::Keychain.set("ai-key", "hunter2") }
      error.message.not_nil!.should_not contain "hunter2"
    end
  end

  it "finds and installs an update" do
    Azu::Native.fake do |shell|
      shell.answer("update.check") { nil }
      Azu::Native::Updater.check.should be_nil
      shell.answer("update.check") { {version: "1.2.0", notes: nil} }
      Azu::Native::Updater.check.should eq Azu::Native::Updater::Update.new("1.2.0", nil)
      percents = [] of Int32
      shell.answer("update.install") do
        shell.emit("update", {percent: 50})
        shell.emit("update", {percent: nil})
        sleep 20.milliseconds
        nil
      end
      Azu::Native::Updater.install { |percent| percents << percent }
      percents.should eq [50]
    end
  end

  it "is unsupported without a shell" do
    expect_raises(Azu::Native::Unsupported) { Azu::Native.notify("Hello") }
    expect_raises(Azu::Native::Unsupported) { Azu::Native::Keychain.get("ai-key") }
  end
end
