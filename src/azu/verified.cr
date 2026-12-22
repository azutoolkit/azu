module Azu
  # Marks a type whose code `azu verify` holds to stricter rules (its `verified` step): no `not_nil!`, `.as(`,
  # `uninitialized`, `rescue Exception` or bare `rescue`, no SQL text built at run time, no `Process.run` or `system`,
  # no `sleep`. It does nothing at run time; core defines it (and `Verify::Exempt`) so code can carry them without `require "azu/verify"`.
  annotation Verified
  end

  module Verify
    # Mutes one check of `azu/verify` for the endpoint it is on: `@[Azu::Verify::Exempt("access.agent_writes",
    # because: "agents work without a person here")]`. The reason is required; the finding is still listed, as
    # exempt, with it.
    annotation Exempt
    end
  end
end
