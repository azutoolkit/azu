Azu::Native.on_ready do
  Azu::Native.menu do |bar|
    bar.submenu "File" do |file|
      file.item("New note", keys: "CmdOrCtrl+N") do
        Azu::Native::Window.visit("/notes/new")
      end
      file.role :quit
    end
  end
  Azu::Native.shortcut("CmdOrCtrl+Shift+N") do
    Azu::Native::Window.show
  end
end
