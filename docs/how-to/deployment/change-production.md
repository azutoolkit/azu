# Change production from the dashboard

Run a task or switch a feature flag of a deployed app from its dev dashboard. The page only asks: you read what would happen in your
terminal, and sign it with your SSH key. The app writes that down before it makes the change.

Set up [looking at production](inspect-production.md) first. You need the [Azu CLI](https://azutoolkit.org/docs/cli/) with
`azu connect --edit`.

## 1. Say which tasks may run there

A task runs from the dashboard of a deployed app only when it says so:

```crystal
module Blog
  include Azu # the app file has this already

  task "users:unlock", "Lets somebody sign in again", args: ["email"], remote: true do |task|
    task.puts "unlocked #{task["email"]}"
  end
end
```

Whoever asks sees the arguments and everything the task prints, and the audit log keeps the arguments. Print no secret, and take none.

Feature flags need nothing in code but a [store that every process reads](../../reference/api/features.md#stores), such as Redis.

## 2. Turn it on

In the environment of the app, then restart it:

```bash
REMOTE_DASHBOARD_EDIT=tasks,flags
```

Without this variable nothing can be changed, whatever the client asks for.

## 3. Make a change

```bash
azu connect ledger --edit --reason "Ada is locked out"
```

1. The page has a red **EDIT MODE** bar. Press **Run** at a task, or the switch of a flag. Nothing has changed yet.
2. Read the terminal: it shows the app, the task, its arguments and what runs before it. Answer `y`.
3. The app checks the signature, records the change and makes it. The page and the terminal show how it went.

You have two minutes to answer, and half an hour in edit mode. Only one person is in edit mode on an instance at a time. Connect without
`--edit` when you only want to look.

{% hint style="danger" %}
A task runs in the process that serves your visitors, with all it may do. Keep it short, and make it safe to run twice: a deploy or a
restart ends it in the middle. Start a [job](../../reference/api/joobq-bridge.md) from it for anything long.
{% endhint %}

## Have a second person sign

Where [an approver is named](inspect-production.md#ask-a-second-person), your own signature is not enough: an approver signs each change,
within fifteen minutes and before your session ends. `azu connect` prints what to send them, they run `azu approve`, and you paste their answer.

## Turn it off

Take `REMOTE_DASHBOARD_EDIT` out of the environment and restart the app. Looking goes on as before.

## See also

- [Remote dashboard: edit mode](../../reference/dev/remote-dashboard.md#edit-mode)
- [Tasks](../../reference/api/tasks.md)
- [Feature flags](../../reference/api/features.md)
