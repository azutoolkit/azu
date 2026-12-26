module NativeTerminal
  # One terminal tab: a shell of the person's own, in their home folder.
  class ShellChannel < Azu::Native::TerminalChannel
    ws "/terminal"

    def start(columns : Int32, rows : Int32) : Azu::Native::Terminal
      Azu::Native::Terminal.new(directory: Path.home, columns: columns, rows: rows)
    end
  end
end
