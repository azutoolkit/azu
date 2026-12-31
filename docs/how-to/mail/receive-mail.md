---
description: Take mail from your own mail server, Postmark, SendGrid, Mailgun or Amazon SES, and keep each one in the database.
---

# Receive email

Before you start: an app with the [CQL bridge](../../reference/api/cql-bridge.md), the tables of
[Keep mail](../../reference/api/mailbox.md#keep-mail), and an address that the sender of the mail can reach over HTTPS.

{% hint style="info" %}
With the Azu CLI, `azu mailbox:install` writes the tables, the initializer and the routes file, and
`azu generate mailbox Support support@example.org` a mailbox with its route. Then go on with
[your provider](#choose-a-secret).
{% endhint %}

{% stepper %}
{% step %}
#### Mount the app that takes mail

<!-- prelude -->
```crystal
require "azu"
require "azu/mailbox/ingress"

AppDB = Azu::CQL.schema { }

Azu::Mailbox.bind(AppDB)
Azu::App.default.routes { mount Azu::Mailbox.app, at: "/inbound" }
```

Its addresses need no CSRF token. Nothing around them changes.
{% endstep %}

{% step %}
#### Choose a secret

Each sender has a variable. Without it, its address answers 404.

| Sender | Address | Variable |
|---|---|---|
| Your mail server | `/inbound/relay` | `MAILBOX_RELAY_PASSWORD` |
| Postmark | `/inbound/postmark` | `MAILBOX_POSTMARK_PASSWORD` |
| SendGrid | `/inbound/sendgrid` | `MAILBOX_SENDGRID_PASSWORD` |
| Mailgun | `/inbound/mailgun/mime` | `MAILBOX_MAILGUN_SIGNING_KEY` |
| Amazon SES | `/inbound/ses` | `MAILBOX_SES_TOPIC` |

You make up the passwords: `openssl rand -hex 24` writes one. In production one of under 20 characters stops the start.
Production also needs `MAIL_URL`, as for [sending email](send-email.md): a mailbox may answer a mail.
{% endstep %}

{% step %}
#### Tell the sender where to send

See the section of yours below.
{% endstep %}

{% step %}
#### Try it

```bash
printf 'From: ada@example.com\r\nSubject: Hello\r\n\r\nHi\r\n' |
  curl -i -u "azu:$MAILBOX_RELAY_PASSWORD" -H 'Content-Type: message/rfc822' \
    -H 'X-Original-To: support@example.org' --data-binary @- http://localhost:4000/inbound/relay
```

It answers 204, and the log says `Kept inbound mail 1 from relay`. Send it twice: the mail is kept once.
{% endstep %}
{% endstepper %}

## Postmark

In the settings of the inbound stream:

1. Set the webhook to `https://azu:PASSWORD@example.com/inbound/postmark`.
2. Tick **Include raw email content in JSON payload**. Without it every mail is refused with 422, and the log says why.

## SendGrid

In the settings of Inbound Parse:

1. Set the destination to `https://azu:PASSWORD@example.com/inbound/sendgrid`.
2. Tick **POST the raw, full MIME message**.

## Mailgun

1. Set `MAILBOX_MAILGUN_SIGNING_KEY` to the account's HTTP webhook signing key. It is not the API key.
2. Add a route with the action `forward("https://example.com/inbound/mailgun/mime")`. The end `mime` matters: only then
   does Mailgun send the raw mail.
3. With more than one process, let them share the tokens that were used:

```crystal
Azu::CONFIG.mailbox.replays = Azu::Mailbox::Replays::Redis.new(Azu::Redis.acquire)
```

Mailgun signs a time and a token, not the mail. So a token is good for one mail and for five minutes; the server's clock
must be right.

## Amazon SES

SES hands each mail to an SNS topic, and SNS sends it to the app.

1. Create a topic of the type Standard and set `MAILBOX_SES_TOPIC` to its ARN. Start the app with it.
2. Add an HTTPS subscription to `https://example.com/inbound/ses`. Leave **raw message delivery** off: it drops the
   signature. The app confirms the subscription itself; the log says so.
3. In SES, add a receipt rule with one of these actions:

| Action | For |
|---|---|
| Deliver to an S3 bucket, with the topic as its SNS topic | any mail |
| Publish to an SNS topic, with the encoding Base64 | small mail only: SES bounces one over 150 KB |

For the bucket, name it and give the app a key that may read it (`s3:GetObject`):

```bash
MAILBOX_SES_BUCKET="my-mails"                       # s3://my-mails?region=us-east-1 when not in the topic's region
AWS_ACCESS_KEY_ID="..."
AWS_SECRET_ACCESS_KEY="..."
```

azu deletes nothing there. Give the bucket a lifecycle rule that does, after some days.

## Postfix

`/etc/azu-inbound.conf`, readable by the script's user only:

```
url = "https://example.com/inbound/relay"
user = "azu:PASSWORD"
```

`/usr/local/bin/azu-inbound`, executable:

```bash
#!/bin/sh
# Hands one mail from Postfix to the app. $1 is the recipient, the mail comes on standard input.
status=$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 60 \
  --config /etc/azu-inbound.conf \
  --header 'Content-Type: message/rfc822' --header "X-Original-To: $1" --data-binary @-)

case "$status" in
  204) exit 0 ;;  # kept
  413) exit 65 ;; # too large: Postfix sends it back to the sender
  *) exit 75 ;;   # Postfix keeps it and tries again
esac
```

The 75 matters: with any other failure Postfix sends the mail back to its sender while your app restarts. In
`/etc/postfix/master.cf`, and with the domain in `main.cf`:

```
# master.cf
azu  unix  -  n  n  -  -  pipe
  flags=Rq user=azu-inbound argv=/usr/local/bin/azu-inbound ${original_recipient}

# main.cf
relay_domains = example.org
transport_maps = inline:{ example.org=azu: }
azu_destination_recipient_limit = 1
```

Postfix has a limit of its own, `message_size_limit`, 10 MB unless you change it.

## Do something with it

A kept mail is `pending` until a mailbox of yours processes it. [Route mail](../../reference/api/mailbox.md#route-mail) shows
the class, the routes and the jobs. Without routes and jobs every mail stays `pending`.

The CLI shows what became of them: `azu mailbox:list`. `azu mailbox:deliver mail.eml` has your mailbox process a mail from a
file, without a server or a worker.

## When a mail does not arrive

| Answer | What it means | What the sender does |
|---|---|---|
| 401 | wrong password or signature, or a clock that is off | tries again for some hours |
| 404 | the variable is not set | tries again |
| 415, 422 | no raw mail in the request; the log names the setting | tries again |
| 503 | the database or the storage is down, or SES names a bucket the app cannot read; the log says which | tries again |
| 403 (Postmark), 406 (Mailgun), 413 | over `config.mailbox.limits` | Postmark, Mailgun and the Postfix script give up; SendGrid tries again |

{% hint style="warning" %}
This was built from published code that receives these formats, and tested with requests made after it, not with accounts at
the providers. Send yourself a mail through yours before you rely on it.
{% endhint %}

## See also

- [Mailbox](../../reference/api/mailbox.md): what a kept mail offers, and why nothing in it can be trusted
- [Send email](send-email.md)
