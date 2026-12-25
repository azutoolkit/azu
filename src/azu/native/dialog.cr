module Azu
  module Native
    # The system's own windows for choosing files and asking questions. A call returns when the person has answered,
    # so it holds up its request but nothing else.
    #
    # ```
    # pictures = Azu::Native::Dialog.open("Choose pictures", multiple: true, types: {"Pictures" => ["png", "jpg"]})
    # target = Azu::Native::Dialog.save("Export", name: "notes.csv")
    # Azu::Native::Dialog.confirm("Delete this note?", ok: "Delete")
    # ```
    module Dialog
      enum Kind
        Info
        Warning
        Error
      end

      # The files the person chose; empty when they cancelled. *types* maps a name to file extensions.
      def self.open(title : String? = nil, *, multiple : Bool = false, directory : Path | String? = nil,
                    types : Hash(String, Array(String)) = {} of String => Array(String)) : Array(Path)
        paths Native.call("dialog.open", {title: title, multiple: multiple, directory: directory.try(&.to_s), types: types}, timeout: nil)
      end

      # The folder the person chose, or nil.
      def self.folder(title : String? = nil, *, directory : Path | String? = nil) : Path?
        paths(Native.call("dialog.folder", {title: title, directory: directory.try(&.to_s)}, timeout: nil)).first?
      end

      # Where the person wants a file written, or nil. They have agreed to replace a file that is there.
      def self.save(title : String? = nil, *, name : String? = nil, directory : Path | String? = nil,
                    types : Hash(String, Array(String)) = {} of String => Array(String)) : Path?
        answer = Native.call("dialog.save", {title: title, name: name, directory: directory.try(&.to_s), types: types}, timeout: nil)
        answer.as_s?.try { |path| Path[path] }
      end

      # Says something, and waits until it was read.
      def self.message(text : String, *, title : String? = nil, kind : Kind = Kind::Info) : Nil
        ask(text, title, kind, nil, nil)
      end

      # Whether the person agreed. Closing the window is a no.
      def self.confirm(text : String, *, title : String? = nil, kind : Kind = Kind::Warning, ok : String = "OK", cancel : String = "Cancel") : Bool
        ask(text, title, kind, ok, cancel)
      end

      private def self.ask(text, title, kind, ok, cancel) : Bool
        Native.call("dialog.message", {text: text, title: title, kind: kind.to_s.downcase, ok: ok, cancel: cancel}, timeout: nil).as_bool? || false
      end

      private def self.paths(answer : JSON::Any) : Array(Path)
        (answer.as_a? || [] of JSON::Any).map { |path| Path[path.as_s] }
      end
    end

    # Shows a notification of the system. The person may have turned them off; nobody is told then.
    def self.notify(title : String, body : String? = nil) : Nil
      call("notify", {title: title, body: body})
    end
  end
end
