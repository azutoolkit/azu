@[Azu::Verified]
class Account
  # azu verify refuses in here:
  # not_nil!, .as(...), uninitialized, a bare rescue,
  # interpolated SQL, Process.*, system and sleep
end
