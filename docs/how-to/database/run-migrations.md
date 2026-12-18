---
description: Change the database with CQL migrations; azu db:migrate regenerates the schema file from it.
---

# Run migrations

A migration is a class that subclasses `CQL::Migration(version)` and describes one change in `def change`.
`azu db:migrate` applies the pending migrations in version order and records each one in `cql_schema_migrations`.
`azu db:rollback` undoes them, last change first. Both commands then regenerate `src/db/schema.cr` from the database:
you write migrations, and the schema file is their output.

Before you start, you need a project made by `azu new`, with models from [Create models](create-models.md). The
examples on this page start from the two migrations `azu generate model` wrote for users and posts:

<!-- prelude -->
```crystal
# src/initializers/cql_config.cr
require "sqlite3"
require "azu/cql"

Azu::CQL.configure do |c|
  c.db = ENV["DATABASE_URL"]? || "sqlite3://./db/acme_#{ENV["CRYSTAL_ENV"]? || "development"}.db"
end

# src/db/migrations/20261218200442_create_users.cr
class CreateUsers < CQL::Migration(20261218200442_i64)
  def change
    create_table :users do
      primary :id, Int64, auto_increment: true
      text :name
      text :email, unique: true
      timestamps
    end
  end
end

# src/db/migrations/20261218200443_create_posts.cr
class CreatePosts < CQL::Migration(20261218200443_i64)
  def change
    create_table :posts do
      primary :id, Int64, auto_increment: true
      text :title
      text :body
      boolean :published, default: false
      column :user_id, Int64
      timestamps
      foreign_key [:user_id], references: :users, references_columns: [:id]
    end
  end
end

# src/db/schema.cr, as azu db:migrate writes it
# Generated from the database by `azu db:migrate` and `azu db:rollback`: do not edit, change it with a migration.
AcmeDB = Azu::CQL.schema :acme_db do
  table :users do
    primary :id, Int64
    text :name
    text :email, unique: true
    timestamps
  end

  table :posts do
    primary :id, Int64
    text :title
    text :body
    boolean :published, default: "0"
    bigint :user_id
    timestamps
    foreign_key [:user_id], references: :users, references_columns: [:id]
  end
end
```

## Generate a migration

`azu generate model` writes the migration that creates the model's table. `azu generate migration` writes a migration
on its own, named after what it does:

```bash
azu generate migration CreateTags name:string
azu generate migration AddBioToUsers bio:string
azu generate migration RemoveBioFromUsers bio:string
```

The file is `src/db/migrations/<timestamp>_<name>.cr`, and the timestamp is the migration's version. A
`Create<Table>` migration gets a `create_table`. `Add<Columns>To<Table>` and `Remove<Columns>From<Table>` get one
`add_column` or `remove_column` per attribute. Read the file before you run it.

## Create a table

`create_table` takes the table's columns in a block. Rolling back drops the table:

```crystal
class CreateComments < CQL::Migration(20261218210000_i64)
  def change
    create_table :comments do
      primary :id, Int64, auto_increment: true
      references :post, on_delete: :cascade # post_id, its index and its foreign key
      text :body
      timestamps
    end
  end
end
```

Every column is `NOT NULL` unless you pass `null: true`. The other column options are `default:` (a literal value),
`unique:`, `size:` and `index: true`. Each Crystal type has a helper:

| Crystal type | Helper | SQL (SQLite / PostgreSQL) |
| --- | --- | --- |
| `Int32` | `integer` | INTEGER |
| `Int64` | `bigint` | INTEGER / BIGINT |
| `Float64` | `double` | DOUBLE / DOUBLE PRECISION |
| `String` | `text`, `varchar` | TEXT / VARCHAR |
| `Bool` | `boolean` | BOOLEAN |
| `Time` | `timestamp`, `date` | TIMESTAMP / DATE |
| `JSON::Any` | `json` | TEXT / JSONB |
| `Slice(UInt8)` | `blob` | BLOB / BYTEA |

The other declarations in the block:

- `column :name, Type` takes the Crystal type directly.
- `primary` takes `Int32`, `Int64` or `UUID`.
- `timestamps` adds `created_at` and `updated_at`.
- `references :post` adds `post_id`, with an index and a foreign key to `posts`. `on_delete:` takes `:cascade`,
  `:restrict`, `:set_null`, `:set_default` or `:no_action`.
- `index [...]`, `unique_constraint [...]` and `check_constraint "..."` add indexes and constraints.

SQLite enforces foreign keys because `Azu::CQL.schema` opens its connections with `foreign_keys` on.

`create_join_table` creates the table behind a many-to-many association. For posts and tags, that is `posts_tags`,
with a `post_id` and a `tag_id`, each a foreign key, indexed together as unique:

```crystal
class CreateTags < CQL::Migration(20261218210100_i64)
  def change
    create_table :tags do
      primary :id, Int64, auto_increment: true
      text :name, unique: true
    end
    create_join_table :posts, :tags
  end
end
```

## Change a table

`change_table` groups changes to one table. For a single change, call the verb with the table as its first argument:

```crystal
class AddProfileToUsers < CQL::Migration(20261218210200_i64)
  def change
    change_table :users do
      add_column :bio, String, null: true
      add_column :age, Int32, null: false, default: 0
      rename_column :name, :full_name
    end
    add_index :posts, [:user_id, :created_at]
  end
end
```

`add_column` makes a nullable column unless you pass `null: false`; pass a `default:` with it, which fills the rows
already in the table. A rollback undoes each change, last first, so each change has to say enough to be undone:

| Change | Undone by | On SQLite |
| --- | --- | --- |
| `add_column`, `add_index`, `add_reference` | removing it | `add_reference` needs `foreign_key: false` |
| `rename_column`, `rename_table :posts, :articles` | the opposite rename | yes |
| `remove_column :users, :bio, String, null: true` | adding the column back: give its type | yes |
| `remove_index`, `remove_reference` | adding it back: give the same arguments | yes |
| `drop_table :tags do ... end` | creating the table from the block | yes |
| `add_foreign_key`, `remove_foreign_key` | the opposite change | raises |
| `change_column :posts, :views, Int64` | nothing: write `up` and `down` | raises |

On SQLite, declare foreign keys in `create_table`, since SQLite cannot add them to an existing table or change a
column's type. A change that cannot be undone raises `CQL::IrreversibleMigration` on rollback, before anything runs.
Examples are `remove_column :users, :bio` without a type, and `drop_table` without a block.

## Change data

`execute` runs SQL and has no inverse, so put it in `reversible`:

```crystal
class AddSlugToPosts < CQL::Migration(20261218210300_i64)
  def change
    add_column :posts, :slug, String, null: true
    reversible do |dir|
      dir.up { execute "UPDATE posts SET slug = lower(replace(title, ' ', '-'))" }
    end
    add_index :posts, :slug, unique: true
  end
end
```

On rollback, a `dir.down { ... }` block runs at the same place among the changes. When the two directions are not
mirror images, define `up` and `down` instead of `change`, with the same verbs in each. Related guides:

- To update a large table in batches, see
  [CQL: Migrate data in batches](https://azutoolkit.github.io/azu/docs/cql/how-to/migrations/add-columns#migrate-data-in-batches).
- To keep data changes apart from schema changes, run `azu generate data:migration BackfillSlugs`. It writes the
  migration to `src/db/data_migrations/`, and `azu db:data:migrate` runs those.

## Run them

```bash
azu db:migrate                            # apply every pending migration
azu db:migrate --version 20261218210200   # apply the pending ones up to and including this version
azu db:status                             # list applied and pending migrations
azu db:rollback                           # undo the newest migration
azu db:rollback --steps 3                 # undo the three newest
```

`azu db:setup` creates the database and migrates it (`--seed` also seeds it). `azu db:reset` drops and recreates the
database, then migrates and seeds it (`--no-seed` skips the seeds).

{% hint style="warning" %}
`azu db:migrate --steps N` applies the pending migrations among the first N in version order, not the next N pending
ones. `azu db:rollback --version V` rolls back as many of the newest migrations as there are versions up to and
including V. Migrate with `--version`, and roll back with `--steps`.
{% endhint %}

## The schema file

After `azu db:migrate` or `azu db:rollback`, `src/db/schema.cr` declares every table as the database now has it,
including `cql_schema_migrations` and the indexes and foreign keys the migrations added. After `CreateComments`
above, the file gains this table:

<!-- skip -->
```crystal
  table :comments do
    primary :id, Int64
    bigint :post_id
    text :body
    timestamps
    index [:post_id]
    foreign_key [:post_id], references: :posts, references_columns: [:id], on_delete: :cascade
  end
```

Models bind to the file's tables with `db_context`, and `change_table` reads a table's columns from it. Do not edit
the file, because the next migrate or rollback rewrites it. Commit it with the migrations. It holds no URL: the
connection comes from `src/initializers/cql_config.cr`.

Some commands leave the file alone: `azu db:verify` and `azu db:migrate --test-rollback`. A migrate also leaves it
alone when it was not declared with `Azu::CQL.schema`.

### From code

A task or a spec runs the same migrations through the migrator. Require the migration files first, because each class
registers itself when it is defined. `auto_sync: false` leaves the schema file alone:

```crystal
migrator = AcmeDB.migrator(CQL::MigratorConfig.new(auto_sync: false))

migrator.up                           # apply every pending migration
migrator.up_to(20261218210200_i64)    # apply the pending ones up to and including this version
migrator.rollback(steps: 3)           # undo the three newest
migrator.redo                         # undo the newest migration, then apply every pending one
migrator.pending_migrations           # the classes not applied yet
```

## See also

- [Create models](create-models.md)
- [Query data](query-data.md)
- [CQL: Create a migration](https://azutoolkit.github.io/azu/docs/cql/how-to/migrations/create-migration)
- [Working with databases](../../tutorials/working-with-databases.md)
