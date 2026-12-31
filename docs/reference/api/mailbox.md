---
description: "Azu::Mailbox: reads a raw email into its addresses, bodies and files, keeps each inbound mail once in the database, receives it over HTTP, and its limits."
---

# Mailbox

`require "azu/mailbox"` reads email that others send. It is opt-in (`require "azu"` alone does not load it), loads
[`azu/mail`](mail.md) and needs no extra shard. It reads mail, [keeps it](#keep-mail) and
[receives it](#receive-mail) from a mail server or a provider. Routing it to your code is not there yet.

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
| `status` | `Mailbox::Status` | `Pending`, `Processing`, `Delivered`, `Failed` or `Bounced`; nothing changes it yet |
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
  certificate and the confirmation are asked for at `https://sns.<region of the topic>.amazonaws.com` and nowhere else,
  without redirects. An object is read only from `MAILBOX_SES_BUCKET`.
- `Handler::CSRF` lets these exact addresses through, and no others under the same prefix.

| Setting | Default | Notes |
|---|---|---|
| `config.mailbox.relay_password`, `postmark_password`, `sendgrid_password`, `mailgun_signing_key` | the variables above | nil turns the address off |
| `config.mailbox.ses_topic` | `MAILBOX_SES_TOPIC` | the ARN of the topic; one that is none stops the start |
| `config.mailbox.ses_bucket` | `MAILBOX_SES_BUCKET` | the bucket of the receipt rule: its name, or `s3://name?region=eu-west-1` when it is not in the topic's region. Read with `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN` |
| `config.mailbox.replays` | `Replays::Memory.new` | the used tokens of Mailgun. `Replays::Redis.new(Azu::Redis.acquire)` shares them between processes; without Redis no mail passes, and Mailgun sends it again |

In a strict environment the app does not start when `Mailbox.app` is used and no variable is set, or a password has fewer than
20 characters.

## Limits

`config.mailbox.limits = Azu::Mailbox::Limits.new(bytes: 5 * 1024 * 1024)` changes one for the app and keeps the others.

| Limit | Default | Over it |
|---|---|---|
| `bytes` | 25 MB | `Mailbox::TooLarge` is raised before anything is read |
| `depth` | 20 | the inner parts are not opened |
| `parts` | 500 | the rest is left out |
| `header_lines`, `header_bytes` | 1000, 256 KB | the rest is left out; counted for the message and for each part |

A message is read in memory, and its decoded files take about as much again.
