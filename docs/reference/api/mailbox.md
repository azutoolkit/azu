---
description: "Azu::Mailbox: reads a raw email into its addresses, bodies and files, keeps each inbound mail once in the database, receives it over HTTP, routes it to your code, and its limits."
---

# Mailbox

`require "azu/mailbox"` reads email that others send. It is opt-in (`require "azu"` alone does not load it), loads
[`azu/mail`](mail.md) and needs no extra shard. It reads mail, [keeps it](#keep-mail) and
[receives it](#receive-mail) from a mail server or a provider, and [gives it to your code](#route-mail).

<!-- prelude -->
```crystal
require "azu"
require "azu/mailbox"

raw = <<-MAIL
  From: Ada Lovelace <ada@example.com>
  To: support@example.org
  Subject: =?utf-8?Q?Caf=C3=A9?=

  The coffee is cold.
  MAIL

mail = Azu::Mailbox.parse(raw)
mail.from.try(&.email) # => "ada@example.com"
mail.subject           # => "Café"
mail.text              # => "The coffee is cold."
```

## Trust nothing in it

Anyone can send a mail that says anything:

- **`from` proves nothing** about who sent it. Do not sign someone in, or act for them, because of it.
- **`html` is a stranger's markup.** Never print it with `| safe`; show `text`, or the HTML in a sandboxed `<iframe>`.
- **`content_type` and `filename`** are what the sender says. Serve files as downloads, as
  [Azu::Storage](storage.md) does.

## API

### `Azu::Mailbox`

| Signature | Returns | Notes |
|---|---|---|
| `Mailbox.parse(raw, limits = config.mailbox.limits)` | `Mailbox::Mail` | `raw` is `Bytes` or a `String`. Raises `Mailbox::TooLarge` over `limits.bytes`, and nothing else |

### `Azu::Mailbox::Mail`

| Method | Returns | Notes |
|---|---|---|
| `from`, `reply_to` | [`Mail::Address?`](mail.md#azumailaddress) | the first one |
| `to`, `cc`, `bcc` | `Array(Mail::Address)` | the members of a group, without its name |
| `recipients` | `Array(Mail::Address)` | `to`, `cc` and `bcc`, each address once |
| `subject` | `String` | on one line; empty when there is none |
| `text`, `html` | `String?` | the first of each that is not a file; UTF-8 without NUL, line ends are `\n` |
| `attachments` | `Array(Mailbox::Attachment)` | every other part: files, images of the HTML, further texts, forwarded mails |
| `date` | `Time?` | when the sender says it was sent |
| `message_id`, `in_reply_to`, `references` | `String?`, `String?`, `Array(String)` | without angle brackets |
| `header(name)`, `headers(name)` | `String?`, `Array(String)` | the first, or all of that name, decoded and on one line |
| `automatic?` | `Bool` | sent by a program: an automatic reply, a list, a mail that could not be delivered. Do not answer one, or two programs may answer each other for ever |
| `problems` | `Array(Mailbox::Problem)` | what could not be read |

### `Azu::Mailbox::Attachment`

| Method | Returns | Notes |
|---|---|---|
| `filename` | `String?` | without a path or control characters, at most 255 bytes; nil when the sender gave none |
| `content_type` | `String` | `application/octet-stream` when what the sender wrote is no type |
| `content` | `Bytes` | decoded |
| `content_id` | `String?` | the HTML shows it with `<img src="cid:...">` |

A forwarded mail is an attachment of type `message/rfc822`. Its text is never taken for that of the sender; read it with
`Azu::Mailbox.parse(attachment.content)`.

## Malformed mail

It does not raise. What can be read is there, and `problems` names what could not. The words say nothing of the content,
so they can be logged.

| Problem | What happened |
|---|---|
| `BrokenHeader` | a line among the headers is none; it is left out |
| `TooManyHeaders`, `TooManyParts` | the rest was left out |
| `TooDeep` | parts nested too deep are an attachment, unopened |
| `BrokenParts` | parts without their separator, or without the last one |
| `BrokenEncoding` | base64 or quoted-printable with something else in it, or another encoding |
| `UnknownCharset` | read as UTF-8, or as Windows-1252 when it is not valid UTF-8 |
| `BrokenAddress` | an address nobody can write to is not in the lists; `header("From")` still has it |
| `BrokenDate` | `date` is nil |

UTF-7 is an unknown charset on purpose: it hides markup from whoever looks for it.

## Keep mail

`require "azu/mailbox/cql"` keeps each mail that arrives in the database, once. It loads the [CQL bridge](cql-bridge.md).
Add this migration, `src/db/migrations/20270102000000_create_azu_mailbox.cr`, and run `azu db:migrate`:

<!-- prelude -->
```crystal
require "azu/mailbox/cql"

class CreateAzuMailbox < CQL::Migration(20270102000000_i64)
  def change
    create_table :azu_inbound_emails do
      primary :id, Int64, auto_increment: true
      varchar :checksum, size: 64
      varchar :status, size: 16
      varchar :provider, size: 32
      varchar :recipient, size: 254, null: true
      varchar :mailbox, size: 255, null: true
      bigint :byte_size
      timestamp :created_at
      timestamp :updated_at
      index :checksum, unique: true
      index [:status, :created_at], name: "idx_azu_inbound_emails_status"
    end

    create_table :azu_inbound_email_sources do
      primary :id, Int64, auto_increment: true
      bigint :inbound_email_id
      blob :content
      foreign_key :inbound_email_id, references: :azu_inbound_emails
      index :inbound_email_id, unique: true
    end
  end
end
```

Say which schema has the tables, once, after it is loaded. Then hand it what arrives:

```crystal
AppDB = Azu::CQL.schema { }

Azu::Mailbox.bind(AppDB)

def take(raw : Bytes, recipient : String) : Nil
  email = Azu::Mailbox::InboundEmail.receive!(raw, provider: "relay", recipient: recipient)
  return if email.duplicate?
  puts email.mail.subject
end
```

The rows say when a mail came, from which provider and for which address. What it says is in the raw message only. That
has a table of its own, so listing mails does not read them.

### `Azu::Mailbox::InboundEmail`

A CQL model with `checksum`, `status`, `provider`, `recipient`, `mailbox`, `byte_size`, `created_at` and `updated_at`.

| Signature | Returns | Notes |
|---|---|---|
| `InboundEmail.receive!(raw, provider, recipient = nil)` | `InboundEmail` | keeps the mail, or answers the one that is there. `recipient` is the address the provider delivered to. Raises `TooLarge` before anything is written |
| `duplicate?` | `Bool` | `receive!` found it: the provider sent it again |
| `status` | `Mailbox::Status` | `Pending`, `Processing`, `Delivered`, `Failed` or `Bounced`: see [Route mail](#route-mail) |
| `raw` | `Bytes` | as it came; raises `Mailbox::NotFound` when it is gone |
| `mail` | `Mailbox::Mail` | parsed when first asked for |
| `purge` | `Nil` | deletes the row and the raw message; the same mail can then come again |

- Two mails are the same when the raw message and the recipient are. One mail to two addresses of the app is two mails.
- The `Message-ID` does not count. The sender chooses it, and could keep another mail out with it.
- `receive!` does not parse, so nothing in a mail can keep it from being kept.

### Raw mail in storage

`require "azu/mailbox/storage"` keeps new raw messages with [`config.storage`](storage.md) instead of in
`azu_inbound_email_sources`. It needs the tables of [Storage records](storage-records.md) and `Azu::Storage.bind`. Mails the
table has from before are still read there. `config.mailbox.sources = Azu::Mailbox::Sources::Table.new` keeps using the table.

Use it on MySQL: its `BLOB` column ends at 64 KB. MySQL is not tested.

## Receive mail

`require "azu/mailbox/ingress"` loads `azu/mailbox/cql` and takes mail over HTTP.
[Receive email](../../how-to/mail/receive-mail.md) says how to set up each sender.

```crystal
require "azu/mailbox/ingress"

Azu::App.default.routes { mount Azu::Mailbox.app, at: "/inbound" }
```

| Address | On when this is set | Proof | Raw mail | Recipient |
|---|---|---|---|---|
| `/relay` | `MAILBOX_RELAY_PASSWORD` | Basic authentication | the body, `message/rfc822` | the header `X-Original-To` |
| `/postmark` | `MAILBOX_POSTMARK_PASSWORD` | Basic authentication | JSON, `RawEmail` | `OriginalRecipient` |
| `/sendgrid` | `MAILBOX_SENDGRID_PASSWORD` | Basic authentication | form, `email` | `to` in `envelope` |
| `/mailgun/mime` | `MAILBOX_MAILGUN_SIGNING_KEY` | HMAC-SHA256 of `timestamp` and `token` | form, `body-mime` | `recipient` |
| `/ses` | `MAILBOX_SES_TOPIC` | the signature of SNS, and the topic | JSON, `content`, or an object in S3 | `receipt.recipients` |

- 204 is answered once the mail is committed. A mail that is there already is a 204 too. One mail to several recipients is
  kept once for each.
- The name in Basic authentication does not matter. The password is checked before the body is read.
- A mail over `limits.bytes` is refused with 413, to Postmark with 403 and to Mailgun with 406, which end their retries. A body
  that no mail within the limit can have is not read to its end. `config.upload` does not count here.
- The log names the provider, the row and the size. It has no address, subject or text.
- For SES the topic is compared first: a valid signature alone only says that some AWS account sent the message. The
  certificate and the confirmation are asked for at `https://sns.<region of the topic>.amazonaws.com`
  (`.amazonaws.com.cn` for a topic in China) and nowhere else, without redirects. An object is read only from `MAILBOX_SES_BUCKET`.
- `Handler::CSRF` lets these exact addresses through, and no others under the same prefix.

| Setting | Default | Notes |
|---|---|---|
| `config.mailbox.relay_password`, `postmark_password`, `sendgrid_password`, `mailgun_signing_key` | the variables above | nil turns the address off |
| `config.mailbox.ses_topic` | `MAILBOX_SES_TOPIC` | the ARN of the topic; one that is none stops the start |
| `config.mailbox.ses_bucket` | `MAILBOX_SES_BUCKET` | the bucket of the receipt rule: its name, or `s3://name?region=eu-west-1` when it is not in the topic's region. Read with `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN` |
| `config.mailbox.replays` | `Replays::Memory.new` | the used tokens of Mailgun. `Replays::Redis.new(Azu::Redis.acquire)` shares them between processes; without Redis no mail passes, and Mailgun sends it again |

In a strict environment the app does not start when `Mailbox.app` is used and no variable is set, or a password has fewer than
20 characters.

## Route mail

`azu/mailbox/cql` has this too. A mailbox is a class of yours that processes one mail; routes say which mail goes where.

<!-- prelude -->
```crystal
class SupportMailbox < Azu::Mailbox::Base
  before_processing :known_sender

  def process : Nil
    puts mail.subject # save a ticket here
  end

  private def known_sender
    bounced! unless mail.from.try(&.email.ends_with?("@example.com"))
  end
end

class CatchAllMailbox < Azu::Mailbox::Base
  def process : Nil
    puts "Nobody took mail #{inbound_email.id}"
  end
end

Azu::Mailbox.routing do
  route "support@example.org", to: SupportMailbox
  route /^support\+\w+@/, to: SupportMailbox
  route ->(email : Azu::Mailbox::InboundEmail) { email.mail.attachments.any? }, to: SupportMailbox
  route :all, to: CatchAllMailbox
end
```

The first route that fits wins. A `String` is a whole address; a `Regex` sees the address in lower case. Both look at
`recipient`, the address the provider delivered to. Only without one do they look at `To`, `Cc` and `Bcc`, which the sender
writes.

### `Azu::Mailbox::Base`

| Member | Notes |
|---|---|
| `process` | yours to write |
| `mail`, `inbound_email` | what the message says, and its row |
| `before_processing :a, :b` | methods to call first, in order; those of the parent class come before them |
| `bounced!` | turns the mail down without an answer. The other steps and `process` are not called |
| `bounce_with(message)` | turns it down and sends a [`Mail::Message`](mail.md) as the answer, in the same thread |

`bounce_with` answers no `automatic?` mail, and marks its answer as automatic, so that two programs do not write to each
other for ever. Remember that anyone can write any sender: the answer may reach someone who sent nothing.

### Process mail in jobs

`require "azu/mailbox/joobq"`, after `azu/mailbox/cql` and [`azu/joobq`](joobq-bridge.md), queues each mail once it is
committed. Without routes nothing is queued.

```crystal
require "azu/joobq"
require "azu/mailbox/joobq"

JoobQ.configure do
  queue Azu::CONFIG.mailbox.queue, 2, Azu::Mailbox::RoutingJob

  scheduler do
    every 5.minutes, Azu::Mailbox::SweepJob
    every 1.day, Azu::Mailbox::IncinerationJob
  end
end
```

Put the `scheduler` block in the program that runs the worker: JoobQ starts a schedule in every process that loads it.

| Job | Does |
|---|---|
| `RoutingJob` | `InboundEmail#route` |
| `SweepJob` | queues mails again that wait for more than 5 minutes, or that a worker died with. Without it a mail that came while Redis was down stays pending |
| `IncinerationJob` | deletes delivered, bounced and failed mails `config.mailbox.keep_for` after they came |

| Signature | Returns | Notes |
|---|---|---|
| `email.route` | `Bool` | processes the mail now. False when it is finished or another process has it. Raises what the mailbox raised |
| `email.route_later` | `Bool` | queues it. False when Redis is down; always true inside a transaction |
| `InboundEmail.incinerate(older_than = config.mailbox.keep_for)` | `Int32` | how many were deleted |
| `InboundEmail.each_waiting(older_than = 5.minutes) { }` | `Nil` | what `SweepJob` queues |

| Status | Means | Afterwards |
|---|---|---|
| `Pending` | nobody has started | |
| `Processing` | a worker has it | after `processing_timeout` another one may take it |
| `Delivered` | `process` returned | final |
| `Bounced` | your mailbox turned it down | final |
| `Failed` | your code raised, or no route fits | `route` tries again. JoobQ does so by itself when your code raised |

**A mail can be processed again** after an error, or when a worker died. Put what may happen once, such as creating a
ticket, in a transaction at the end of `process`.

| Setting | Default | Notes |
|---|---|---|
| `config.mailbox.queue` | `"mailbox"` | |
| `config.mailbox.processing_timeout` | 1 hour | must be longer than your slowest mail takes, or two workers process it |
| `config.mailbox.keep_for` | 30 days | |

The Mailbox tab of the [development dashboard](../dev/azu-dev.md) shows the routes, the newest mails and their status.
There you can also [write a mail, open one and run one again](../dev/azu-dev.md#inbound-mail-by-hand).
`Instrumentation.on_inbound_mail` reports each mail that came and how it ended to code of yours.

The log has the id of a mail, its mailbox and the class of an error, never what the error said. JoobQ
does log the text of an error and keeps it with the job: raise none that quotes the mail.

## Limits

`config.mailbox.limits = Azu::Mailbox::Limits.new(bytes: 5 * 1024 * 1024)` changes one for the app and keeps the others.

| Limit | Default | Over it |
|---|---|---|
| `bytes` | 25 MB | `Mailbox::TooLarge` is raised before anything is read |
| `depth` | 20 | the inner parts are not opened |
| `parts` | 500 | the rest is left out |
| `header_lines`, `header_bytes` | 1000, 256 KB | the rest is left out; counted for the message and for each part |

A message is read in memory, and its decoded files take about as much again.
