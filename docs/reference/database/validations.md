---
description: "The rules, messages, custom validators and lifecycle of CQL model validations (`CQL::ActiveRecord::Validations`)."
---

# Database validations

`CQL::ActiveRecord::Validations` checks a model's attributes before `save` writes them. It belongs to the CQL shard
(`require "cql"`), and every model that includes `CQL::ActiveRecord::Model` has it. It does not validate HTTP input:
that is the job of [request contracts](../api/request.md), and the two systems are independent.

## API

### validate

Declares the rules for one attribute. The attribute is a symbol naming a readable property or getter of the model;
a typo stops compilation with `unknown attribute`:

```text
validate :attribute, rule: expected, ..., message: "text"
```

Calling `validate` again for the same attribute adds rules to the earlier ones.

Rules are evaluated in the order written. A rule that fails adds one `Error` with the default message below, or with
`message:` when given (one custom message is used for every rule of that call).

An unknown rule name stops compilation: `unsupported predicate ... Supported predicates: eq, exclude, gt, gte, in, lt, lte,
match, size, presence, required, confirmation, accept, uniqueness; options: message, on, if, unless, allow_nil,
allow_blank.`

### Validation rules

| Rule | Passes when | Default message |
| --- | --- | --- |
| `presence: true` | value is not `nil` and not empty (`String`, `Array`, `Hash`) | `<attr> must be present` |
| `required: true` | value is not `nil` | `<attr> is required` |
| `size: 2..50` / `size: 6` | `value.size` is in the range / equals the integer | `<attr> must have a size of <expected>` |
| `match: /re/` | the string matches the regular expression | `<attr> must match the pattern <expected>` |
| `eq: x` | `value == x` | `<attr> must be equal to <x>` |
| `gt: n`, `gte: n`, `lt: n`, `lte: n` | numeric (or `Time`) comparison | `<attr> must be greater than <n>`, ... |
| `in: [...]` / `in: 1..10` | the value is in the array or range | `<attr> must be included in <expected>` |
| `exclude: [...]` | the value is not in the array or range | `<attr> must not be included in <expected>` |
| `accept: true` | the value is `true`, `"true"`, `"1"`, `"on"` or `"yes"` (`accept: ["a", "b"]` for a custom set) | `<attr> must be accepted` |
| `confirmation: :other` | the value equals the property `other` (both set) | `<attr> confirmation doesn't match` |
| `uniqueness: true` | no other row has the value (`{scope: :team_id}` limits the check to rows with the same `team_id`, `{case_sensitive: false}` ignores case) | `<attr> has already been taken` |

The `in` and `exclude` messages print the Crystal literal as written, so an array of strings reads
`status must be included in ["active", "archived"] of ::String`; pass `message:` for user-facing text.

`uniqueness` runs one query per rule and does not check a `nil` value. Back it with a unique index: when two writers pass
the check at the same time, the index refuses the second, and `save` reports that as the same error.

{% hint style="warning" %}
A `nil` value fails every other rule: `gt: 0` on an `Int32?` property that is `nil` fails, and `confirmation` fails unless
both properties are set. For an optional value add `allow_nil: true`. `match` does not compile on a nilable property
without it.
{% endhint %}

`presence` calls `empty?`, so it does not compile on numbers; use `required: true` or a comparison for those.
There is no `length`, `format`, `numericality`, `inclusion` or `exclusion`.

### Rule options

These options apply to every rule of the `validate` call:

| Option | Meaning |
| --- | --- |
| `message: "text"` | replaces the default messages |
| `on: :create`, `on: :update` | runs the rules in that context only; any symbol works with `valid?(:symbol)` |
| `if: :method`, `unless: :method` | runs the rules when the model's method answers true, or false |
| `allow_nil: true` | skips the rules for `nil` |
| `allow_blank: true` | skips the rules for `nil`, a blank string and an empty collection |

```crystal
require "sqlite3"
require "azu/cql"

# src/db/schema.cr, as azu db:migrate writes it from the migrations
AcmeDB = Azu::CQL.schema :acme do
  table :accounts do
    primary :id, Int64
    text :name
    text :slug
    text :email
    text :code
    integer :age
    double :score
    text :role
    text :username
    boolean :terms, default: false
    text :password, null: true
  end
end

class Account
  include CQL::ActiveRecord::Model(Int64)
  db_context AcmeDB, :accounts

  property name : String
  property slug : String
  property email : String
  property code : String
  property age : Int32
  property score : Float64
  property role : String
  property username : String
  property terms : Bool = false
  property password : String?

  @[DB::Field(ignore: true)]
  property password_confirmation : String?

  # presence, size (Range or exact), match
  validate :name, presence: true, size: 2..100
  validate :code, size: 6
  validate :email, match: /\A[^@\s]+@[^@\s]+\z/, message: "is not an email address"
  validate :slug, match: /\A[a-z0-9-]+\z/

  # gt, gte, lt, lte, eq
  validate :age, gte: 18, lt: 150
  validate :score, gt: 0.0, lte: 100.0

  # in, exclude
  validate :role, in: %w(user admin moderator)
  validate :username, exclude: %w(admin root system)

  # accept, confirmation, required
  validate :terms, accept: true
  validate :password, required: true
  validate :password_confirmation, confirmation: :password

  def initialize(@name : String, @slug : String, @email : String, @code : String, @age : Int32, @score : Float64, @role : String, @username : String)
  end
end

account = Account.new("Al", "al", "al@example.com", "abc123", 30, 5.0, "user", "al")
account.valid?   # => false (terms not accepted, password missing)
```

### Custom messages

`message:` replaces the default text for every rule in the same `validate` call. Split the rules over separate calls to
give each its own message:

```crystal
require "sqlite3"
require "azu/cql"

# src/db/schema.cr, as azu db:migrate writes it from the migrations
AcmeDB = Azu::CQL.schema :acme do
  table :people do
    primary :id, Int64
    text :email
    integer :age
  end
end

class Person
  include CQL::ActiveRecord::Model(Int64)
  db_context AcmeDB, :people

  property email : String
  property age : Int32

  validate :email, required: true, message: "is required for registration"
  validate :age, gt: 0, message: "must be positive"

  def initialize(@email : String, @age : Int32)
  end
end

Person.new("a@example.com", 0).errors.map(&.message)   # => ["must be positive"]
```

### Custom validators

`validate_with :check_dates` runs a method of the model after the rules; the method calls `errors.add(:field, "message")`
for what is wrong. It takes `on:`, `if:` and `unless:` too.

For a check that several models share, or that needs a class of its own, subclass
`CQL::ActiveRecord::Validations::CustomValidator`, return the failures from `valid?` and attach it with `use`. The
class has all the rule predicates available as helper methods (`presence?`, `gt?`, `match?`, ...). `use` takes one
or more validators (`use UniqueEmail, AdultsOnly`) and can be called again; the errors of the `use` validators come
before those of the `validate` rules:

```crystal
require "sqlite3"
require "azu/cql"

# src/db/schema.cr, as azu db:migrate writes it from the migrations
AcmeDB = Azu::CQL.schema :acme do
  table :orders do
    primary :id, Int64
    text :number
    double :total
    double :discount, null: true
  end
end

class OrderRules < CQL::ActiveRecord::Validations::CustomValidator
  def initialize(@record : Order)
  end

  def valid? : Array(CQL::ActiveRecord::Validations::Error)
    errors = [] of CQL::ActiveRecord::Validations::Error

    # optional value: only validated when present
    if discount = @record.discount
      errors << CQL::ActiveRecord::Validations::Error.new(:discount, "cannot exceed the total") if discount > @record.total
    end

    # only on create
    if @record.new_record? && Order.exists?(number: @record.number)
      errors << CQL::ActiveRecord::Validations::Error.new(:number, "has already been taken")
    end

    errors
  end
end

class Order
  include CQL::ActiveRecord::Model(Int64)
  db_context AcmeDB, :orders

  property number : String
  property total : Float64
  property discount : Float64?

  validate :total, gt: 0.0
  use OrderRules

  def initialize(@number : String, @total : Float64, @discount : Float64? = nil)
  end
end

Order.new("A-1", 10.0, 20.0).errors.map(&.message)   # => ["cannot exceed the total"]
```

### Checking validity

### valid?

Runs the validations and returns `true` when there are no errors; `invalid?` is the opposite. The context is `:create` for
a new record and `:update` for a saved one, unless you pass one: `valid?(:publish)`.

### errors

Returns a `CQL::Errors` with what the last `valid?`, `validate!` or `save` found. It is not computed again when an
attribute changes, so call `valid?` again; a record that was never validated is validated now. Neither `valid?` nor
`errors` runs callbacks, so call your normalization yourself first when a `before_validation` callback matters.

`CQL::Errors` is an `Enumerable` of `CQL::ActiveRecord::Validations::Error`, each with a `field` (`Symbol`), a `message`
(`String`) and a `type` (`Symbol?`, the rule that failed). It also has `full_messages`, `messages_for(:field)`,
`include?(:field)`, `details`, `to_h`, `add`, `delete` and `clear`:

```crystal
require "sqlite3"
require "azu/cql"

# src/db/schema.cr, as azu db:migrate writes it from the migrations
AcmeDB = Azu::CQL.schema :acme do
  table :users do
    primary :id, Int64
    text :name
    text :email
  end
end

class User
  include CQL::ActiveRecord::Model(Int64)
  db_context AcmeDB, :users

  property name : String
  property email : String

  validate :name, presence: true
  validate :email, match: /@/

  def initialize(@name : String, @email : String)
  end
end

user = User.new("", "nope")

user.valid?                                   # => false
user.errors.each { |error| puts "#{error.field}: #{error.message}" }
messages = user.errors.map(&.message)         # => ["name must be present", "email must match the pattern /@/"]
by_field = user.errors.group_by(&.field)      # Hash(Symbol, Array(Error))
name_errors = user.errors.select { |error| error.field == :name }
```

### validate!

Raises `CQL::ActiveRecord::Validations::ValidationError` (a `CQL::RecordInvalid`; message: all error messages joined with
`,`) when invalid and returns `true` otherwise. `save!` and the instance `create!` raise the same error for an invalid
record. `save` returns `false` for an invalid record, and when a callback returns `false`; `save!` raises
`CQL::RecordNotSaved` for that callback.

{% hint style="warning" %}
The class-level `create!(**fields)`, `update!`, `update_by`, `update_all` and the bulk deletes do not validate.
{% endhint %}

## Behavior

### Validation lifecycle

`save` (and `save!`) performs, in order:

1. `created_at`/`updated_at` are set
2. `before_validation` callbacks
3. validation; an invalid record stops here (`save` returns `false`, `save!` raises `ValidationError`)
4. `after_validation` callbacks; an `errors.add` in one stops the save as a failed rule does
5. `before_save`, then `before_create` or `before_update`
6. the `INSERT` or `UPDATE`, inside the `around_save` and `around_create` or `around_update` callbacks
7. `after_create` or `after_update`, then `after_save`
8. `after_commit`, once the outermost transaction has committed

The write and the callbacks of step 7 run in one transaction, so one that raises undoes the write. A `before_*` or
`after_validation` callback returning `false` stops the sequence and `save` returns `false`.

```crystal
require "sqlite3"
require "azu/cql"

# src/db/schema.cr, as azu db:migrate writes it from the migrations
AcmeDB = Azu::CQL.schema :acme do
  table :users do
    primary :id, Int64
    text :name
    text :email
  end
end

class User
  include CQL::ActiveRecord::Model(Int64)
  db_context AcmeDB, :users

  property name : String
  property email : String

  before_validation :normalize_data

  validate :email, match: /@/

  def initialize(@name : String, @email : String)
  end

  private def normalize_data
    @email = email.downcase.strip
    @name = name.strip
    true
  end
end

User.new(" Ada ", " ADA@EXAMPLE.COM ").save
```

## See also

- [CQL API](cql-api.md)
- [Create models](../../how-to/database/create-models.md#model-with-validations)
- [Validate requests](../../how-to/validation/validate-requests.md)
