require "../../spec_helper"
require "../../../src/azu/mailbox/mailbox"

private alias Mailbox = Azu::Mailbox
private alias Problem = Azu::Mailbox::Problem

private def fixture(name : String) : Bytes
  File.open("#{__DIR__}/../../fixtures/mailbox/#{name}.eml", &.getb_to_end)
end

# *raw* with the line ends of a mail.
private def read(raw : String, limits : Mailbox::Limits = Mailbox::Limits.new) : Mailbox::Mail
  Mailbox.parse(raw.gsub("\n", "\r\n"), limits)
end

private def body(content : Bytes | String, headers : String) : Mailbox::Mail
  Mailbox.parse("#{headers}\r\n\r\n".to_slice + content.to_slice)
end

private def part(headers : String, content : String = "x") : String
  "--b\n#{headers}\n\n#{content}\n"
end

private def filename(disposition : String) : String?
  read("Content-Type: application/pdf\nContent-Disposition: #{disposition}\n\nx").attachments.first.filename
end

describe Azu::Mailbox do
  it "reads a mail with both bodies, an image in it and a file" do
    mail = Mailbox.parse(fixture("nested"))
    mail.problems.should be_empty
    mail.from.should eq(Azu::Mail::Address.new("ada@example.com", "Lovelace, Ada"))
    mail.to.map(&.email).should eq(%w[support@app.example.org bob@app.example.org])
    mail.to.last.name.should eq("Bob (Sales)")
    mail.recipients.size.should eq(2)
    mail.subject.should eq("Invoice for January\tand February".tr("\t", " "))
    mail.date.should eq(Time.utc(2026, 1, 1, 10))
    {mail.message_id, mail.in_reply_to, mail.references}.should eq({"one@example.com", "zero@app.example.org", %w[first@app.example.org zero@app.example.org]})
    mail.text.should eq("Hello — a long line that goes on.")
    mail.html.should eq(%(<p>Hello <img src="cid:logo@example.com"></p>))
    logo, invoice = mail.attachments
    {logo.filename, logo.content_type, logo.content_id, logo.content[1, 3]}.should eq({"logo.png", "image/png", "logo@example.com", "PNG".to_slice})
    {invoice.filename, invoice.content_type, String.new(invoice.content)}.should eq({"invoice.pdf", "application/pdf", "%PDF-1.4"})
    mail.headers("received").size.should eq(2)
    mail.headers("received").last.should contain("from [192.0.2.1]")
    mail.automatic?.should be_false
  end

  it "reads back what azu/mail writes" do
    sent = Azu::Mail::Message.new(to: ["Zoë <zoe@example.com>", "bob@example.com"], cc: "eve@example.com", from: %("O'Hara, \\"Ada\\"" <ada@example.com>), reply_to: "help@example.com",
      subject: "Größe und mehr: ein Betreff, der über mehrere Wörter geht 🎉🎉🎉", text: "Zeile 1\nZeile 2 ü", html: "<p>ü</p>")
    sent.attach("Übersicht der Größen.pdf", Bytes.new(1000, &.to_u8!), "application/pdf")
    sent.inline("logo.png", "png", "image/png")
    mail = Mailbox.parse(sent.to_rfc822)
    mail.problems.should be_empty
    {mail.to, mail.cc, mail.reply_to}.should eq({sent.to, sent.cc, sent.reply_to})
    mail.from.not_nil!.email.should eq("ada@example.com")
    {mail.subject, mail.text, mail.html}.should eq({sent.subject, sent.text, sent.html})
    mail.attachments.compact_map(&.filename).sort!.should eq(["logo.png", "Übersicht der Größen.pdf"])
    mail.attachments.find!(&.filename.==("Übersicht der Größen.pdf")).content.should eq(Bytes.new(1000, &.to_u8!))
  end

  it "keeps a forwarded mail as a file, and never takes its text for the sender's" do
    mail = Mailbox.parse(fixture("forwarded"))
    {mail.text, mail.from.try(&.email)}.should eq({"See below.", "ada@example.com"})
    file = mail.attachments.first
    file.content_type.should eq("message/rfc822")
    Mailbox.parse(file.content).text.should eq("Please pay.")
  end

  it "keeps a second text instead of losing it" do
    mail = read("Content-Type: multipart/mixed; boundary=b\n\n#{part("Content-Type: text/plain", "one")}#{part("Content-Type: text/plain", "two")}--b--\n")
    mail.text.should eq("one")
    {mail.attachments.first.filename, mail.attachments.first.content}.should eq({nil, "two".to_slice})
  end

  describe "charsets" do
    it "reads those that people still send" do
      mail = Mailbox.parse(fixture("japanese"))
      {mail.from.try(&.name), mail.subject, mail.text.try(&.strip)}.should eq({"こんにちは", "こんにちは", "こんにちは"})
      body(Bytes[0x63, 0xE9, 0x80], "Content-Type: text/plain; charset=ISO-8859-1").text.should eq("cé€")
      body(Bytes[0x93, 0x61, 0x94], "Content-Type: text/plain; charset=\"Windows-1252\"").text.should eq("“a”")
      # without a name, or with a wrong one
      body(Bytes[0x63, 0xE9], "Subject: x").text.should eq("cé")
      body("cé", "Subject: x").text.should eq("cé")
      body(Bytes[0x63, 0xE9], "Content-Type: text/plain; charset=utf-8").text.should eq("c\uFFFD")
    end

    it "gives iconv no other name, and reads the text as well as it can" do
      ["klingon", "UTF-8//TRANSLIT", "utf-7", "../../tmp/evil"].each do |charset|
        mail = body("a +ADw-b", "Content-Type: text/plain; charset=\"#{charset}\"")
        {mail.text, mail.problems}.should eq({"a +ADw-b", [Problem::UnknownCharset]})
      end
    end

    it "has no NUL in a text" do
      mail = body("a\0b", "Subject: =?utf-8?B?YQBi?=")
      {mail.text, mail.subject}.should eq({"ab", "ab"})
    end
  end

  describe "headers" do
    it "joins encoded words, also when a character is split between two" do
      read("Subject: =?utf-8?Q?caf=C3?=\n =?UTF-8?Q?=A9_au?= lait =?iso-8859-1*fr?q?=E9?=\n\n").subject.should eq("café au lait é")
      read("Subject: =?utf-8?B?w6k=?= =?utf-8?B?w6k=?=\n\n").subject.should eq("éé")
      read("Subject: 1 =? 2 ?= =?x?y?z?=\n\n").subject.should eq("1 =? 2 ?= =?x?y?z?=")
    end

    it "is on one line, whatever was encoded in it" do
      mail = read("Subject: =?utf-8?Q?a=0D=0ABcc:_x@example.com?=\nFrom: =?utf-8?Q?a=0D=0Ab?= <ada@example.com>\n\n")
      mail.subject.should eq("a  Bcc: x@example.com")
      mail.from.try(&.name).should eq("a  b")
    end

    it "reads lists of addresses, groups and comments included" do
      mail = read("From: Ada (at work) <ada@example.com>\nTo: Team: a@example.com, B <b@example.com>;, c@example.com (C, really)\nTo: d@example.com\nCc: undisclosed-recipients:;\n\n")
      mail.to.map(&.email).should eq(%w[a@example.com b@example.com c@example.com d@example.com])
      mail.from.try(&.name).should eq("Ada")
      {mail.cc, mail.problems}.should eq({[] of Azu::Mail::Address, [] of Problem})
    end

    it "leaves out an address nobody could answer, and still has the header" do
      mail = read("From: nobody\nTo: <a@example.com, b@example.com\nDate: yesterday\n\nx")
      {mail.from, mail.to.map(&.email), mail.date, mail.header("from")}.should eq({nil, ["b@example.com"], nil, "nobody"})
      mail.problems.should eq([Problem::BrokenAddress, Problem::BrokenDate])
    end

    it "takes no date with a time zone that does not exist" do
      read("Date: Thu, 1 Jan 2026 10:00:00 +9999\n\nx").problems.should eq([Problem::BrokenDate])
    end

    it "reads a mail without any, one from an mbox file, and lines that are no header" do
      {read("Hello\nworld").text, read("").text, read("Hello\nworld").problems}.should eq({"Hello\nworld", "", [] of Problem})
      mail = read("From ada@example.com Thu Jan  1 10:00:00 2026\nSubject: a\nno header\nX-A: b\n\nx")
      {mail.subject, mail.header("x-a"), mail.text, mail.problems}.should eq({"a", "b", "x", [Problem::BrokenHeader]})
    end
  end

  describe "file names" do
    it "reads them in all the ways they are written" do
      filename("attachment; filename=\"a;b \\\"c\\\".pdf\"").should eq("a;b \"c\".pdf")
      filename("attachment; filename=\"=?utf-8?Q?=C3=BC.pdf?=\"").should eq("ü.pdf")
      filename("attachment; filename=\"x.pdf\"; filename*=UTF-8''%C3%BC%20a.pdf").should eq("ü a.pdf")
      filename("attachment;\n filename*1*=%BC;\n filename*0*=UTF-8''%C3;\n filename*2=\"%20.pdf\"").should eq("ü%20.pdf")
      filename("attachment; filename*=iso-8859-1'en'%FC%zz").should eq("ü%zz")
      filename("attachment").should be_nil
    end

    it "has no path and no control character in them, and none is longer than a file system takes" do
      {"../../etc/passwd" => "passwd", "C:\\temp\\a.txt" => "a.txt", ".." => nil, "/" => nil, "invoice\u202Efdp.exe" => "invoice fdp.exe"}.each do |given, name|
        filename("attachment; filename=\"#{given}\"").should eq(name)
      end
      long = filename("attachment; filename=\"#{"ü" * 300}.pdf\"").not_nil!
      {long.bytesize <= 255, long.valid_encoding?, long.ends_with?("ü.pdf")}.should eq({true, true, true})
    end
  end

  describe "broken mail" do
    it "takes bare line feeds and a missing last boundary" do
      raw = "Content-Type: multipart/mixed; boundary=b\n\n#{part("Content-Type: text/html", "<b>")}#{part("Content-Type: image/png\nContent-Transfer-Encoding: base64", "aGk=")}"
      [raw, raw.gsub("\n", "\r\n")].each do |sent|
        mail = Mailbox.parse(sent)
        {mail.html, mail.attachments.first.content, mail.problems}.should eq({"<b>", "hi".to_slice, [Problem::BrokenParts]})
      end
    end

    it "does not take a longer boundary for its own" do
      read("Content-Type: multipart/mixed; boundary=b\n\n--b\n\n--bb\n--b--\n").text.should eq("--bb")
    end

    it "shows a mail whose parts cannot be found" do
      ["multipart/mixed", "multipart/mixed; boundary=other"].each do |type|
        mail = read("Content-Type: #{type}\n\nHello")
        {mail.text, mail.problems}.should eq({"Hello", [Problem::BrokenParts]})
      end
    end

    it "decodes what it can" do
      {"aGVs\r\nbG8" => true, "aGk=\r\naGk=" => true, "aG!k=" => false, "aGkaG" => false, "a" => false}.each do |sent, clean|
        mail = body(sent, "Content-Transfer-Encoding: BASE64 (yes)")
        mail.problems.empty?.should eq(clean)
      end
      body("aGk=\r\naGk=", "Content-Transfer-Encoding: base64").text.should eq("hihi")
      mail = body("a=3Db=C3=A9 =  \r\nc=zz=", "Content-Transfer-Encoding: quoted-printable")
      {mail.text, mail.problems}.should eq({"a=bé c=zz", [Problem::BrokenEncoding]})
      body("x", "Content-Transfer-Encoding: x-uuencode").problems.should eq([Problem::BrokenEncoding])
    end
  end

  it "knows a mail that a program sent" do
    ["Auto-Submitted: auto-replied (vacation)", "Precedence: bulk", "Return-Path: <>", "List-Id: <a.example.com>", "Content-Type: multipart/report; boundary=b"].each do |header|
      read("#{header}\n\nx").automatic?.should be_true
    end
    ["Auto-Submitted: no", "Precedence: normal", "Return-Path: <ada@example.com>"].each { |header| read("#{header}\n\nx").automatic?.should be_false }
  end

  describe "limits" do
    it "refuses a mail over the size, before it reads any" do
      Mailbox.parse("Subject: a\n", Mailbox::Limits.new(bytes: 11)).subject.should eq("a")
      error = expect_raises(Mailbox::TooLarge) { Mailbox.parse("Subject: ab\n", Mailbox::Limits.new(bytes: 11)) }
      error.message.to_s.should_not contain("ab")
    end

    it "leaves out what is over the others" do
      mail = read("X: 1\nY: 2\nZ: 3\n\nx", Mailbox::Limits.new(header_lines: 2))
      {mail.header("Y"), mail.header("Z"), mail.text, mail.problems}.should eq({"2", nil, "x", [Problem::TooManyHeaders]})
      read("X: 1\nY: #{"y" * 100}\n\nx", Mailbox::Limits.new(header_bytes: 50)).problems.should eq([Problem::TooManyHeaders])

      many = "Content-Type: multipart/mixed; boundary=b\n\n" + part("Content-Type: image/png") * 5 + "--b--\n"
      mail = read(many, Mailbox::Limits.new(parts: 3))
      {mail.attachments.size, mail.problems}.should eq({3, [Problem::TooManyParts]})

      deep = (1..50).reduce("Content-Type: text/plain\n\nx") { |inner, level| "Content-Type: multipart/mixed; boundary=b#{level}x\n\n--b#{level}x\n#{inner}\n--b#{level}x--" }
      mail = read(deep)
      {mail.text, mail.attachments.size, mail.problems}.should eq({nil, 1, [Problem::TooDeep]})
      read(deep, Mailbox::Limits.new(depth: 50)).text.should eq("x")
    end

    it "takes time that grows with the size, not with its square" do
      size = 256 * 1024
      headers = {"To: " + "a," * (size // 2), "To: " + "<" * size, "Subject: " + "=?" * (size // 2), "Subject: é" + "=?utf-8?q?a?= " * (size // 14),
                 "To: " + "(" * size, "Content-Type: text/plain" + ";a=b" * (size // 4), "References: " + "<a" * (size // 2)}
      headers.each do |header|
        Time.measure { Mailbox.parse(header + "\n\nx", Mailbox::Limits.new(header_bytes: size * 2)) }.should be < 2.seconds
      end
      file = "A" * 76 + "\r\n"
      large = "Content-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: image/png\r\nContent-Transfer-Encoding: base64\r\n\r\n#{file * (24 * 1024 * 1024 // 78)}--b--\r\n"
      Time.measure { Mailbox.parse(large).attachments.first.content.size.should be > 17_000_000 }.should be < 5.seconds
    end
  end

  it "never raises, whatever is done to a mail" do
    corpus = %w[nested forwarded japanese].map { |name| fixture(name) }
    pieces = ["\r\n", "\n", "\r\n\r\n", "--", "--outer", "--b", "=?", "?=", "=?utf-8?Q?", "=?iso-2022-jp?B?", ";", "\"", "(", "<", ">", ":", "\\", "=", "=E", "*0*=", "''", "%", "\0", "\xFF", "é",
              "Content-Type: multipart/mixed; boundary=", "Content-Transfer-Encoding: base64\r\n", "charset=utf-16", "charset=gb18030", "Date: Thu, 99 Jan 2026 99:99:99 +9999\r\n"].map(&.to_slice)
    seed = ENV["AZU_FUZZ_SEED"]?.try(&.to_u64) || 20261230_u64
    random = Random.new(seed)
    3000.times do |round|
      bytes = corpus.sample(random).to_a
      random.rand(1..8).times do
        at = random.rand(bytes.size + 1)
        case random.rand(4)
        when 0 then bytes[at] = random.rand(256).to_u8 if at < bytes.size
        when 1 then bytes.delete_at(at, random.rand(1..200)) if at < bytes.size
        when 2 then bytes[at...at] = pieces.sample(random).to_a
        else        bytes[at...at] = bytes[random.rand(bytes.size + 1)..].first(300)
        end
      end
      begin
        mail = Mailbox.parse(Slice.new(bytes.to_unsafe, bytes.size))
        texts = [mail.subject, mail.text, mail.html, mail.message_id] + mail.attachments.flat_map { |file| [file.filename, file.content_type, file.content_id] }
        texts.compact.all? { |text| text.valid_encoding? && !text.includes?('\0') }.should be_true
        mail.automatic?
        mail.recipients
      rescue ex
        fail "round #{round} of AZU_FUZZ_SEED=#{seed}: #{ex.inspect_with_backtrace}"
      end
    end
  end
end
