---
description: "Azu::Mailer, Azu::Mail::Message and the SMTP, provider API, log and memory transports: what they accept, what they refuse and how delivery is configured."
---

# Mail

`require "azu/mail"` adds email: mailers that render Jinja templates, a message type that writes its own MIME
document, and transports that deliver it. It is opt-in (`require "azu"` alone does not load it) and needs no
extra shard. It sends mail, over SMTP or a provider's HTTP API. To read mail others send, see
[Mailbox](mailbox.md).

<!-- prelude -->
```crystal
require "azu"
require "azu/mail"

class UserMailer < Azu::Mailer
  default from: "Blog <noreply@example.com>"

  def welcome(name : String, email : String) : Azu::Mail::Message
    mail to: email, subject: "Welcome, #{name}", template: "mailers/user/welcome", data: {name: name}
  end
end

UserMailer.new.welcome("Ada", "ada@example.com").deliver
```

`mail` renders `mailers/user/welcome.html.jinja` and `mailers/user/welcome.text.jinja` from the app's template
directories. One of the two is enough; with both the message is `multipart/alternative`.

## API

### `Azu::Mailer`

| Signature | Returns | Notes |
|---|---|---|
| `Mailer.new(config = Azu.current_config)` | the mailer | `config` supplies the templates and the default sender |
| `default from:, reply_to:` (macro) | | the sender and reply address of every message this mailer builds |
| `mail(to:, subject:, template:, data: nil, from: nil, cc: nil, bcc: nil, reply_to: nil, attachments: [])` | `Mail::Message` | `to`, `cc` and `bcc` take a `String`, an `Address` or a list of either; `attachments` takes `Mail::Attachment`s |

### `Azu::Mail::Message`

| Signature | Returns | Notes |
|---|---|---|
| `Message.new(to:, subject:, from: nil, cc: nil, bcc: nil, reply_to: nil, text: nil, html: nil, headers: {}, attachments: [])` | the message | for mail that needs no template; `headers` is a `Hash(String, String)` |
| `attach(filename, content, content_type = "application/octet-stream")` | `self` | `content` is `Bytes` or a `String` |
| `inline(filename, content, content_type, cid = filename)` | `self` | a file the HTML body shows with `<img src="cid:logo.png">` |
| `header(name, value)` | `self` | an extra header; the message's own (`From`, `Subject`, `Content-Type`, ...) cannot be replaced |
| `recipients` | `Array(Mail::Address)` | `to`, `cc` and `bcc`, each address once |
| `validate!` | `Nil` | raises `InvalidMessage` unless there is a sender, a recipient, a one-line subject and a body, and an HTML body when there are inline files |
| `deliver(transport = Azu::Mail.config.transport)` | `Nil` | sends now; raises what the transport raises |
| `deliver_later(queue = Azu::Mail.config.queue, in: nil)` | `Bool` | with `require "azu/mail/joobq"`; see [Queued delivery](#queued-delivery) |
| `to_rfc822` | `String` | the message as it travels |

### `Azu::Mail::Attachment`

`Attachment.new(filename, content, content_type = "application/octet-stream", content_id = nil)` is a file for
`attachments:`. `content` is `Bytes` or a `String`; with a `content_id` the file is an inline one. A file name with a line
break, a quote or a path raises `InvalidMessage`.

### `Azu::Mail::Address`

`Address.parse` reads `ada@example.com` and `Ada Lovelace <ada@example.com>`. A value with a line break, a second
address, whitespace or angle brackets inside the address raises `InvalidAddress`, so an address taken from a form
cannot add recipients or headers.

### Transports

| Transport | Delivers | Chosen by |
|---|---|---|
| `Transport::Smtp` | over SMTP | `MAIL_URL=smtp://...` or `smtps://...` |
| `Transport::Postmark` | over Postmark's API | `require "azu/mail/postmark"` and `MAIL_URL=postmark:SERVER_TOKEN`; `?stream=broadcasts` names a message stream |
| `Transport::Resend` | over Resend's API | `require "azu/mail/resend"` and `MAIL_URL=resend:API_KEY` |
| `Transport::SendGrid` | over SendGrid's API | `require "azu/mail/sendgrid"` and `MAIL_URL=sendgrid:API_KEY` |
| `Transport::Ses` | over Amazon SES's API v2 | `require "azu/mail/ses"` and `MAIL_URL=ses:eu-west-1`, with `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and, for a temporary key, `AWS_SESSION_TOKEN`; `?configuration_set=NAME` |
| `Transport::Log` | nothing; logs the subject and recipients at `info`, the body at `debug` | `MAIL_URL=log:`, and the default outside a test process |
| `Transport::File` | nothing; writes each message to a directory as an `.eml` file | `MAIL_URL=file:tmp/mails` |
| `Transport::Memory` | nothing; keeps the messages for `Azu::Mail.deliveries` | `MAIL_URL=memory:`, and the default in a test process (`CRYSTAL_ENV=test` or `pipeline`) |

A transport of your own subclasses `Azu::Mail::Transport` and implements `deliver(message : Message) : Nil`. With
`Azu::Mail::Transport.register("name") { |value, from| ... }` it is chosen by `MAIL_URL=name:value`.

### `Azu::Mail`

| Signature | Returns | Notes |
|---|---|---|
| `Azu::Mail.config` | `Mail::Configuration` | the current app's `config.mail` |
| `Azu::Mail.deliveries` | `Array(Mail::Message)` | what the `Memory` transport holds; empty with another transport |
| `Azu::Mail.clear_deliveries` | `Nil` | |

### `Azu::Mail::Preview`

A subclass has one public method without arguments per preview, which returns a `Mail::Message`. `UserMailerPreview`
with a method `welcome` is listed as `UserMailer#welcome` in the dev dashboard's Mail tab. The method runs each time the
page opens, so it must not deliver the message or write anything. Previews are shown in development only.

### `Azu::Mail::TestHelper`

`require "azu/mail/testing"` in a spec and include the module. Both need the `Memory` transport, the default in a test
process.

| Signature | Returns | Notes |
|---|---|---|
| `assert_emails(count, &)` | `Array(Mail::Message)` | fails unless the block delivers exactly `count` messages; returns them in order |
| `assert_no_emails(&)` | `Nil` | |

`deliver_later` delivers when the job runs, so neither counts a message that is only queued.

## Options

| Option | Type | Default | Environment variable |
|---|---|---|---|
| `config.mail.transport` | `Mail::Transport` | from `MAIL_URL` | `MAIL_URL` |
| `config.mail.from` | `Mail::Address?` | none | `MAIL_FROM` |
| `config.mail.queue` | `String` | `mail` | `MAIL_QUEUE` |

`MAIL_URL` forms:

| URL | Connection |
|---|---|
| `smtp://user:password@host:587` | STARTTLS, required |
| `smtps://user:password@host` | TLS from the first byte, port 465 |
| `smtp://localhost:1025?tls=none` | no TLS, for a local mail catcher |
| `file:tmp/mails` | none: `.eml` files in that directory, which a mail program opens |

## Behavior

- **Escaping.** The `.html.jinja` template is autoescaped like a page. The `.text.jinja` template is not.
- **Links.** `{{ absolute_url("/account") }}` in a template is a full address below the `public_url` of the mailer's
  configuration (`PUBLIC_URL`). It never comes from a request, whose `Host` header the client chooses.
- **Layouts.** A template extends a layout like any page: `{% extends "layouts/mailer.html.jinja" %}`.
- **Inline files.** The HTML body and its `inline` files travel as one `multipart/related` part. A content id has letters,
  digits, `.`, `_`, `+` and `-`; give `cid:` when the file name has others.
- **Sender.** A message without `from` takes the mailer's `default from:`, then `config.mail.from`. Without any,
  `deliver` raises `InvalidMessage`.
- **`Bcc`.** `bcc` addresses receive the message and are not written into it.
- **TLS.** The SMTP transport verifies the server's certificate. With `smtp://` it does not continue when the
  server refuses `STARTTLS`. Credentials are sent only over TLS: `tls=none` with a user name is accepted for
  `localhost`, `127.0.0.1` and `::1` only.
- **Errors.** `Transport::Smtp` raises `Azu::Mail::DeliveryError`. `retry?` is true for a `4xx` answer or a network
  failure, false for a `5xx` answer or a certificate that was not accepted. The message never quotes the
  server's answer. Once the server has accepted the message, a failure while saying goodbye is not an error.
- **SMTP time limits.** Connecting may take 10 seconds (`connect_timeout`), each read or write 15 (`io_timeout`) and the
  whole delivery 30 (`deadline`). They are properties of the transport; running out of time is worth a retry.
- **Provider APIs.** They follow the same rule: `retry?` is true for `408`, `429`, `5xx`, a network failure and an answer
  that did not come within 30 seconds (`transport.deadline`), false for anything else the provider refuses. The error
  names the status and, where the provider has one, its error code, never its sentence, which can quote an
  address. No redirect is followed. An answer that got lost can mean that the message was sent, so a retry can send it twice.
- **SES keys.** Only the three variables are read: a key from an instance or container role is not looked up. Pass
  `Cloud::Credentials` to `Transport::Ses.new` to use one, and replace the transport before it expires.
- **Boot check.** In a strict environment (`production` and `staging` by default) `App#start` raises
  `Configuration::BootError` when the transport is `Log`, `File` or `Memory`: mail would be lost silently. A process
  started with `CRYSTAL_ENV=test` or `pipeline` is exempt.
- **Instrumentation.** Each attempt is reported to `Azu::Instrumentation.on_mail` as a `MailEvent`: the mailer's
  name, the transport, the number of recipients, the outcome and the duration. It carries no address, subject
  or body. With `azu/dev` the dev dashboard's Mail tab lists the deliveries.
- **Previews.** The HTML body is shown in a frame without scripts, forms or access to the dashboard; inline files are put
  in place of their `cid:`. A message that could not be sent as it is says why. A preview that raises answers with the
  exception page.

### Queued delivery

`require "azu/mail/joobq"` (after `azu/joobq`) adds `Message#deliver_later` and `Azu::Mail::DeliveryJob`. Register
the job on a queue named `config.mail.queue`:

```crystal
require "azu/joobq"
require "azu/mail/joobq"

JoobQ.configure do
  queue "mail", 2, Azu::Mail::DeliveryJob
end
Azu::Jobs.install

UserMailer.new.welcome("Ada", "ada@example.com").deliver_later
```

The rendered message is stored in the job, attachments included, so the worker sends exactly what the request
rendered and needs no template. `deliver_later` follows
[`Azu::Jobs.enqueue_later`](joobq-bridge.md): inside a request the job is enqueued once the response is a
success. `deliver_later(in: 5.minutes)` sends it that much later. The job raises a `DeliveryError` that is worth a retry, so JoobQ retries it, and logs and drops one
that is not.

## Limits

- No DKIM signing and no connection reuse: each delivery opens one SMTP
  connection. Sign and pool at the relay.
- A queued message lives in Redis until it is sent, body and attachments included. Keep large attachments out
  of `deliver_later`.
- One transport per app. To send some mail elsewhere, pass a transport to `deliver`.

## See also

- [Send email](../../how-to/mail/send-email.md)
- [JoobQ bridge](joobq-bridge.md)
- [Instrumentation](instrumentation.md)
- [Azu::Env](../configuration/env.md)
