---
description: "Azu::Mailbox: reads a raw email into its addresses, bodies and files, keeps each inbound mail once in the database, and its limits."
---

# Mailbox

`require "azu/mailbox"` reads email that others send. It is opt-in (`require "azu"` alone does not load it), loads
[`azu/mail`](mail.md) and needs no extra shard. So far it reads mail and [keeps it](#keep-mail): receiving it from a provider
and routing it to your code are not there yet, so you hand it the raw message yourself.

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

## Limits

`config.mailbox.limits = Azu::Mailbox::Limits.new(bytes: 5 * 1024 * 1024)` changes one for the app and keeps the others.

| Limit | Default | Over it |
|---|---|---|
| `bytes` | 25 MB | `Mailbox::TooLarge` is raised before anything is read |
| `depth` | 20 | the inner parts are not opened |
| `parts` | 500 | the rest is left out |
| `header_lines`, `header_bytes` | 1000, 256 KB | the rest is left out; counted for the message and for each part |

A message is read in memory, and its decoded files take about as much again.
