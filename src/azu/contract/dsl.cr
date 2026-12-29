module Azu
  module Contract
    # `expects`, `ensures` and `invariant` record a clause at compile time; when the type is complete, every
    # instance method a clause names is defined again around the original (`previous_def`), each overload with the
    # same parameters, block and return type:
    #
    # 1. the `expects` of that method;
    # 2. the `old:` snapshots of its `ensures`, taken before the call;
    # 3. the method itself;
    # 4. its `ensures`, given the result and the snapshot;
    # 5. the type's `invariant`s that apply to it.
    #
    # A clause's text is the compiler's rendering of its block with each run of whitespace made one space, so
    # reformatting the code does not change it (nor does a change of spacing inside a string literal).
    macro included
      # :nodoc:
      AZU_CONTRACT_CLAUSES = [] of Nil

      # :nodoc:
      #
      # The instance variables a broken contract reports.
      def __azu_contract_state : Hash(String, String)
        state = {} of String => String
        \{% for ivar in @type.instance_vars %}
          state["@\{{ivar.name}}"] = ::Azu::Contract.describe(\{{ivar.name.stringify}}, @\{{ivar.name}})
        \{% end %}
        state
      end

      # :nodoc:
      #
      # This type's clauses as lock entries (see `Contract::Lock`).
      def self.__azu_contract_entries : Array(::Azu::Contract::Lock::Entry)
        entries = [] of ::Azu::Contract::Lock::Entry
        \{% begin %}
          \{% counts = {} of Nil => Nil %}
          \{% invariants = 0 %}
          \{% for clause in AZU_CONTRACT_CLAUSES %}
            \{% if clause[:kind] == "invariant" %}
              \{% on = clause[:methods].empty? ? "" : " on " + clause[:methods].map(&.id).join(", ") %}
              entries << ::Azu::Contract::Lock::Entry.of(\{{ "#{@type.name} invariant[#{invariants}]" }}, "invariant", \{{ clause[:block].body.stringify.gsub(/\s+/, " ") + on }})
              \{% invariants = invariants + 1 %}
            \{% else %}
              \{% key = "#{clause[:methods][0].id}/#{clause[:kind].id}" %}
              \{% counts[key] = (counts[key] || 0) %}
              \{% text = clause[:block].body.stringify.gsub(/\s+/, " ") + (clause[:old] ? " (old: #{clause[:old]})" : "") %}
              entries << ::Azu::Contract::Lock::Entry.of(\{{ "#{@type.name}##{clause[:methods][0].id} #{clause[:kind].id}[#{counts[key]}]" }}, \{{ clause[:kind] }}, \{{ text }})
              \{% counts[key] = counts[key] + 1 %}
            \{% end %}
          \{% end %}
        \{% end %}
        entries
      end

      macro finished
        \{% names = [] of Nil %}
        \{% for clause in AZU_CONTRACT_CLAUSES %}
          \{% for name in clause[:methods] %}
            \{% names << name unless names.includes?(name) %}
          \{% end %}
        \{% end %}
        \{% for clause in AZU_CONTRACT_CLAUSES %}
          \{% if clause[:kind] == "invariant" && clause[:methods].empty? %}
            \{% raise "#{@type}: invariant applies to the methods that have a contract, and #{@type} has none: name them (invariant(:deposit, :withdraw) { ... })" if names.empty? %}
          \{% end %}
        \{% end %}

        \{% for name in names %}
          \{% methods = @type.methods.select { |method| method.name == name.id } %}
          \{% raise "#{@type}: a contract names #{name.id}, which #{@type} does not define as an instance method" if methods.empty? %}
          \{% clauses = AZU_CONTRACT_CLAUSES.select { |clause| clause[:methods].includes?(name) || (clause[:kind] == "invariant" && clause[:methods].empty?) } %}
          \{% for method in methods %}
            \{% raise "#{@type}##{name.id}: a method with a contract names its block parameter (&block) instead of using yield" if method.accepts_block? && !method.block_arg %}
            \{% visibility = method.visibility == :public ? "" : method.visibility.id %}
            \{{ visibility.id }} def \{{ method.name }}(\{% for arg, index in method.args %}\{% if index == method.splat_index %}*\{% end %}\{{ arg }}, \{% end %}\{% if method.double_splat %}**\{{ method.double_splat }}, \{% end %}\{% if method.block_arg %}&\{{ method.block_arg }}\{% end %})\{% if method.return_type %} : \{{ method.return_type }}\{% end %}
              __azu_contract_arguments = {} of String => String
              # Taken before the call, since the method may change its arguments; not at all when every clause is off.
              \{% modes = [] of Nil %}
              \{% for clause in clauses %}
                \{% modes << clause[:mode] unless modes.includes?(clause[:mode]) %}
              \{% end %}
              if \{% for mode, index in modes %}\{% if index > 0 %} || \{% end %}::Azu::Contract.effective(\{% if mode %}::Azu::Contract::Mode::\{{ mode.id.capitalize }}\{% else %}nil\{% end %}) != ::Azu::Contract::Mode::Off\{% end %}
                \{% for arg in method.args %}
                  \{% unless arg.internal_name.stringify.empty? %}
                    __azu_contract_arguments[\{{ arg.internal_name.stringify }}] = ::Azu::Contract.describe(\{{ arg.internal_name.stringify }}, \{{ arg.internal_name }})
                  \{% end %}
                \{% end %}
              end

              \{% for clause, index in clauses %}
                \{% if clause[:kind] == "expects" %}
                  if (__azu_contract_mode = ::Azu::Contract.effective(\{% if clause[:mode] %}::Azu::Contract::Mode::\{{ clause[:mode].id.capitalize }}\{% else %}nil\{% end %})) != ::Azu::Contract::Mode::Off
                    unless (\{{ clause[:block].body }})
                      ::Azu::Contract.broken(__azu_contract_mode, \{{ "#{@type.name}##{name.id} expects #{clause[:block].body}" }}, __azu_contract_arguments.merge(__azu_contract_state))
                    end
                  end
                \{% elsif clause[:kind] == "ensures" && clause[:old] %}
                  __azu_contract_old_\{{ index }} = \{{ clause[:old] }}
                \{% end %}
              \{% end %}

              \{% if method.block_arg %}
                __azu_contract_result = previous_def(\{% for arg, index in method.args %}\{% if index == method.splat_index %}*\{{ arg.internal_name }}, \{% elsif method.splat_index && index > method.splat_index %}\{{ arg.name }}: \{{ arg.internal_name }}, \{% else %}\{{ arg.internal_name }}, \{% end %}\{% end %}\{% if method.double_splat %}**\{{ method.double_splat }}, \{% end %}&\{{ method.block_arg.name }})
              \{% else %}
                __azu_contract_result = previous_def
              \{% end %}

              \{% for clause, index in clauses %}
                \{% if clause[:kind] == "ensures" %}
                  if (__azu_contract_mode = ::Azu::Contract.effective(\{% if clause[:mode] %}::Azu::Contract::Mode::\{{ clause[:mode].id.capitalize }}\{% else %}nil\{% end %})) != ::Azu::Contract::Mode::Off
                    \{% if clause[:block].args.size > 0 %}\{{ clause[:block].args[0] }} = __azu_contract_result\{% end %}
                    \{% if clause[:block].args.size > 1 %}\{{ clause[:block].args[1] }} = __azu_contract_old_\{{ index }}\{% end %}
                    unless (\{{ clause[:block].body }})
                      __azu_contract_seen = __azu_contract_arguments.merge(__azu_contract_state)
                      __azu_contract_seen["result"] = ::Azu::Contract.describe("result", __azu_contract_result)
                      \{% if clause[:old] %}__azu_contract_seen["old"] = ::Azu::Contract.describe("old", __azu_contract_old_\{{ index }})\{% end %}
                      ::Azu::Contract.broken(__azu_contract_mode, \{{ "#{@type.name}##{name.id} ensures #{clause[:block].body}" }}, __azu_contract_seen)
                    end
                  end
                \{% end %}
              \{% end %}

              \{% for clause in clauses %}
                \{% if clause[:kind] == "invariant" %}
                  if (__azu_contract_mode = ::Azu::Contract.effective(\{% if clause[:mode] %}::Azu::Contract::Mode::\{{ clause[:mode].id.capitalize }}\{% else %}nil\{% end %})) != ::Azu::Contract::Mode::Off
                    unless (\{{ clause[:block].body }})
                      ::Azu::Contract.broken(__azu_contract_mode, \{{ "#{@type.name} invariant #{clause[:block].body} (after ##{name.id})" }}, __azu_contract_arguments.merge(__azu_contract_state))
                    end
                  end
                \{% end %}
              \{% end %}

              __azu_contract_result
            end
          \{% end %}
        \{% end %}
      end
    end

    # What must hold before `method` runs; the block reads the method's arguments and the instance:
    # `expects(:withdraw) { amount > 0 }`. `mode:` (`:check`, `:log`, `:off`) overrides `Contract.mode`.
    macro expects(method, mode = nil, &block)
      {% raise "expects(#{method}) needs a block: expects(#{method}) { amount > 0 }" unless block %}
      {% raise "expects(#{method}) takes no block parameters: it reads the arguments by name" unless block.args.empty? %}
      {% raise "a contract's mode: is :check, :log or :off (got #{mode})" unless mode.is_a?(NilLiteral) || %w[check log off].includes?(mode.id.stringify) %}
      {% AZU_CONTRACT_CLAUSES << {kind: "expects", methods: [method.id.symbolize], block: block, mode: mode, old: nil} %}
    end

    # What must hold after `method` returned. The block's first parameter is the result, its second the `old:`
    # snapshot, a value computed before the call: `ensures(:withdraw, old: balance) { |result, before| result == before - amount }`.
    macro ensures(method, old = nil, mode = nil, &block)
      {% raise "ensures(#{method}) needs a block: ensures(#{method}) { |result| result >= 0 }" unless block %}
      {% raise "ensures(#{method}) takes at most two block parameters: |result, old|" if block.args.size > 2 %}
      {% raise "ensures(#{method}): the block's second parameter is the old: snapshot, and none was given" if block.args.size == 2 && old.is_a?(NilLiteral) %}
      {% raise "a contract's mode: is :check, :log or :off (got #{mode})" unless mode.is_a?(NilLiteral) || %w[check log off].includes?(mode.id.stringify) %}
      {% AZU_CONTRACT_CLAUSES << {kind: "ensures", methods: [method.id.symbolize], block: block, mode: mode, old: (old.is_a?(NilLiteral) ? nil : old)} %}
    end

    # What must hold after each of `methods`, or, naming none, after every method that has a contract:
    # `invariant { balance >= 0 }`.
    macro invariant(*methods, mode = nil, &block)
      {% raise "invariant needs a block: invariant { balance >= 0 }" unless block %}
      {% raise "a contract's mode: is :check, :log or :off (got #{mode})" unless mode.is_a?(NilLiteral) || %w[check log off].includes?(mode.id.stringify) %}
      {% AZU_CONTRACT_CLAUSES << {kind: "invariant", methods: methods.map(&.id.symbolize), block: block, mode: mode, old: nil} %}
    end
  end
end
