---
description: Azu::AppTasks - work a person starts by name, from the terminal, the dev dashboard or a server.
---

# Tasks

A task is work you start by name: seeding, cleaning up, sending a report. It is like a rake task in Ruby, but compiled with the
app, so it can use every model and service, and a typo is a compile error. Tasks need no extra `require`.

```crystal
# src/tasks/users.cr
module Blog
  include Azu # the app file has this already

  task "users:seed", "Create demo users", args: ["count"], needs: ["db:check"] do |task|
    count = task["count"]?.try(&.to_i) || 10
    count.times { |number| task.puts "created user #{number}" }
  end

  task "db:check", "Fail when the database is away" do |task|
    task.puts "the database answers"
  end
end
```

The Azu CLI writes one with `azu generate task users:seed count` and runs it with `azu task users:seed 10`.

## Defining

`task(name, description = "", *, args = [], needs = [], remote = false, &block)` belongs to a module that includes `Azu`. With several apps in one
program, use `app.tasks.define` with the same arguments.

| Argument | Meaning |
| --- | --- |
| `name` | Letters, digits, `_`, `-` and `.`, in parts joined by colons. Taken once, else `ArgumentError` |
| `args` | The names of the arguments, in the order they are given |
| `needs` | Tasks that run first. Each runs once, also when several need it |
| `remote` | `true`: a person may [run it in production](../../how-to/deployment/change-production.md) from the remote dashboard |

The block gets the run, which is an `IO`:

| Method | What it does |
| --- | --- |
| `puts`, `print`, `printf`, `<<` | Writes to where the task was started |
| `[]?(name)` | The argument, or `nil`. A name the task does not declare raises `ArgumentError` |
| `[](name)` | The argument; without it the call ends as a wrong one |
| `invoke(name, arguments = [])` | Runs another task, unless it ran already in this run |

## Running

| Where | How |
| --- | --- |
| The terminal | `azu task`, or `crystal run src/tasks.cr -- users:seed 10` |
| The dev dashboard | The [Task Runner](../dev/azu-dev.md#tools), in development only |
| A deployed app | The [remote dashboard](../dev/remote-dashboard.md#edit-mode) in edit mode, for tasks with `remote: true` |
| A server without a compiler | `crystal build --release src/tasks.cr -o bin/tasks`, then `bin/tasks users:seed 10` |
| Code | `Azu::App.default.tasks.run("users:seed", ["10"], output)` |

`src/tasks.cr` is this program:

```text
require "./blog"

exit Azu::AppTasks.main(ARGV)
```

Arguments are given in order, or as `count=10`. Without a name, or with `--list`, the program lists the tasks; `--json` lists them for a
program. It exits with `0`, with `1` when the task raised, and with `2` for a task or an argument that is not there.

## Good to know

- The app file has to load the tasks: `require "./tasks/**"`, after everything they use. It must not start the server; that is
  the job of a file of its own.
- SQL and log lines of a task carry an id of their own, like a request's.
- A task blocks until it is done. For work that has to survive a restart use a [job](joobq-bridge.md) or a [run](runs.md).
- Do not put secrets in arguments: other programs on the machine can read them, and the audit log keeps them when the
  task is run from the remote dashboard.

## See also

- [Dev tools](../dev/azu-dev.md)
- [Durable runs](runs.md)
