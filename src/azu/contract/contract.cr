# Runtime contracts: `require "azu/contract"`.
#
# A type that includes `Azu::Contract` states what its methods promise: `expects` before a call, `ensures` after it
# and `invariant` after every call that has a contract. A broken promise raises `Azu::Contract::Violation`.
# `Azu::Contract::Lock.entries` lists every contract and every request `validate` rule with a hash of its text, which
# `azu verify` compares with `azu.contracts.lock`. See docs/reference/api/contracts.md.
require "digest/sha256"
require "json"
require "../../azu"
require "./violation"
require "./lock"
require "./dsl"
require "./properties"

module Azu
  module Contract
    # What a broken contract does: `Check` raises `Violation`, `Log` writes a warning and lets the call go on,
    # `Off` does not evaluate the contract.
    enum Mode
      Check
      Log
      Off
    end

    Log = ::Log.for("azu.contract")

    @@mode : Mode? = nil

    # The mode of contracts that name none, in a strict environment (`Azu.strict_environment?`): `AZU_CONTRACTS`
    # (`check`, `log` or `off`) unless it was set in code, else `Check`. Elsewhere every contract is checked.
    def self.mode : Mode
      @@mode ||= Mode.parse?(ENV["AZU_CONTRACTS"]? || "") || Mode::Check
    end

    def self.mode=(@@mode : Mode?) : Mode?
    end

    # The mode a contract runs with: its own (`mode:`) or `mode`, and `Check` outside the strict environments.
    def self.effective(declared : Mode?) : Mode
      return Mode::Check unless Azu.strict_environment?

      declared || mode
    end

    # :nodoc:
    #
    # What the generated code calls when a contract's block was false.
    def self.broken(mode : Mode, contract : String, counterexample : Hash(String, String)) : Nil
      violation = Violation.new(contract, counterexample)
      if mode.log?
        Log.warn { violation.log_line }
      else
        Log.error { violation.log_line }
        raise violation
      end
    end

    # :nodoc:
    #
    # A value for the counterexample: `inspect`, or `[FILTERED]` for a name that looks like a secret.
    def self.describe(name : String, value) : String
      Env.redact(name, value.inspect)
    end
  end
end
