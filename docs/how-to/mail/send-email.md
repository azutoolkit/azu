---
description: Write a mailer, send a message from an endpoint, test it, and deliver over SMTP in production.
---

# Send email

Before you start: an Azu app with a template directory. No extra shard is needed.

{% stepper %}
{% step %}
#### Write the templates

`public/templates/mailers/user/welcome.html.jinja`:

```jinja
<p>Welcome, {{ name }}.</p>
```

`public/templates/mailers/user/welcome.text.jinja`:

```jinja
Welcome, {{ name }}.
```

The HTML template is escaped like any page. The text template is optional; a message that has both lets the
recipient's client choose.
{% endstep %}

{% step %}
#### Write the mailer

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
```
{% endstep %}

{% step %}
#### Send it

```crystal
UserMailer.new.welcome("Ada", "ada@example.com").deliver
```

In development nothing leaves the machine: the log transport writes the subject and the recipients to the log.
To read real mail locally, run a mail catcher and point `MAIL_URL` at it:

```bash
MAIL_URL="smtp://localhost:1025?tls=none"
```

Without a catcher, `MAIL_URL="file:tmp/mails"` writes each message as an `.eml` file that a mail program opens.
{% endstep %}

{% step %}
#### Test it

With `CRYSTAL_ENV=test` (or `pipeline`, the name Azu gives a CI run) messages are kept in memory:

<!-- skip -->
```crystal
require "azu/mail/testing"
include Azu::Mail::TestHelper

it "welcomes a new user" do
  mail = assert_emails(1) { UserMailer.new.welcome("Ada", "ada@example.com").deliver }.first
  mail.subject.should eq("Welcome, Ada")
  mail.html.to_s.should contain("Welcome, Ada.")
end
```
{% endstep %}

{% step %}
#### Deliver in production

Set the SMTP server and the default sender in the environment:

```bash
MAIL_URL="smtp://apikey:secret@smtp.example.com:587"
MAIL_FROM="Blog <noreply@example.com>"
```

Postmark, Resend, SendGrid and Amazon SES can also be used through their HTTP APIs, for hosts that block SMTP: require
the module, for example `azu/mail/postmark`, and set `MAIL_URL="postmark:SERVER_TOKEN"`. See
[Transports](../../reference/api/mail.md#transports).

Without `MAIL_URL` a production app refuses to start instead of dropping mail.
{% endstep %}
{% endstepper %}

## Link to the app and show an image

A mail needs full addresses. Set `PUBLIC_URL="https://example.com"` and use `absolute_url` in the template; an image
that travels with the message is named by its content id:

```jinja
<img src="cid:logo.png" alt="Blog">
<a href="{{ absolute_url("/account") }}">Your account</a>
```

```crystal
UserMailer.new.welcome("Ada", "ada@example.com")
  .inline("logo.png", File.read("public/logo.png"), "image/png")
  .deliver
```

## See a mail while you write it

A preview is a mail built from example data. With the [dev dashboard](../performance/use-dev-dashboard.md) mounted, its
Mail tab lists every preview and opens each with its headers, HTML and text:

```crystal
class UserMailerPreview < Azu::Mail::Preview
  def welcome : Azu::Mail::Message
    UserMailer.new.welcome("Ada", "ada@example.com")
  end
end
```

Reload the page after a change to the template.

## Send from a background job

An SMTP conversation takes time the request should not wait for. With [JoobQ](../jobs/background-jobs.md), require
`azu/mail/joobq`, register `Azu::Mail::DeliveryJob` on the `mail` queue and call `deliver_later` instead of
`deliver`; `deliver_later(in: 1.hour)` waits first. The [Mail reference](../../reference/api/mail.md#queued-delivery) has the setup.

## See also

- [Mail](../../reference/api/mail.md)
- [Receive email](receive-mail.md)
- [Run background jobs](../jobs/background-jobs.md)
- [Render HTML templates](../templates/render-html-templates.md)
