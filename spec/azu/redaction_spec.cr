require "../spec_helper"

describe Azu::Redaction do
  describe ".path" do
    {
      "/orders/42?email=ada@example.com"                       => "/orders/42",
      "/users/show#token"                                      => "/users/show",
      "/users/ada@example.com/edit"                            => "/users/[value]/edit",
      "/invites/XK4F9Q"                                        => "/invites/[value]",
      "/reset/aGVsbG93b3JsZGhlbGxvd29ybGQ"                     => "/reset/[value]",
      "/api/v1/files/0b54dd5f-0f55-4f3b-8b8e-4f2ff31b8f21"     => "/api/v1/files/0b54dd5f-0f55-4f3b-8b8e-4f2ff31b8f21",
      "/password/reset/0b54dd5f-0f55-4f3b-8b8e-4f2ff31b8f21"   => "/password/reset/[value]",
      "/verify/123456"                                         => "/verify/[value]",
      "/login/new"                                             => "/login/new",
      "/call/2125550123"                                       => "/call/[value]",
      "/assets/app.css"                                        => "/assets/app.css",
      "/reset/abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstu" => "/reset/[value]",
      "/a%20b/c"                                               => "/[value]/c",
      "/"                                                      => "/",
      ""                                                       => "",
    }.each do |target, shown|
      it "keeps #{shown.inspect} of #{target.inspect}" do
        Azu::Redaction.path(target).should eq shown
      end
    end
  end

  describe ".text" do
    {
      "No user ada@example.com"                                        => "No user [address]",
      "bad password: \"hunter2\" given"                                => "bad password: [FILTERED] given",
      "api_key=abc123 refused"                                         => "api_key=[FILTERED] refused",
      "Authorization: Bearer abc.def.ghi"                              => "Authorization: [FILTERED] [FILTERED]",
      "sent Bearer abc.def.ghi"                                        => "sent Bearer [FILTERED]",
      "Key (email)=(ada@example.com) already exists"                   => "Key (email)=([value]) already exists",
      "Invalid name 'Ada'"                                             => "Invalid name [value]",
      "User O'Brien has no plan 'gold for Ada'"                        => "User O'Brien has no plan [value]",
      "password='it' was cut: 'Ada Lovelace"                           => "password=[FILTERED] was cut: [value]",
      "card 4111 1111 1111 1111 declined"                              => "card [number] declined",
      "https://ada:hunter2@db.example.com/app"                         => "https://ada:[address]",
      "refused eyJhbGciOiJIUzI1NiJ9abcdef"                             => "refused [key]",
      "undefined method for \"Shop::Order\""                           => "undefined method for \"Shop::Order\"",
      "duplicate key value violates unique constraint \"users_email\"" => "duplicate key value violates unique constraint \"users_email\"",
      "Nil assertion failed"                                           => "Nil assertion failed",
    }.each do |message, shown|
      it "keeps #{shown.inspect}" do
        Azu::Redaction.text(message).should eq shown
      end
    end

    it "leaves nothing of a quoted value that is longer than what is read" do
      Azu::Redaction.text("Invalid payload: \"Ada Lovelace #{"z " * 1000}\"").should eq "Invalid payload: [value]"
    end

    it "is bounded, and takes a message that is not UTF-8" do
      Azu::Redaction.text("a " * 2000).size.should be <= 500
      Azu::Redaction.text(String.new(Bytes[0x61, 0xff, 0x62])).should_not be_empty
    end
  end

  it "keeps an id of a request that looks like one" do
    Azu::Redaction.id("5f0c-ab_1.2:3").should eq "5f0c-ab_1.2:3"
    {"ada@example.com", "a b", "a\n", "", "x" * 65}.each { |id| Azu::Redaction.id(id).should eq "[value]" }
  end

  it "keeps the namespace of a cache key only" do
    Azu::Redaction.cache_key("users:42:ada@example.com").should eq "users:[value]"
    Azu::Redaction.cache_key("ada@example.com").should eq "[value]"
    Azu::Redaction.cache_key("a8f5f167f44f4964e6c998dee827110c").should eq "[value]"
  end
end

describe Azu::QueryAnalysis do
  describe ".shape" do
    {
      "SELECT * FROM users WHERE email = 'ada@x.io' AND id = 7" => "SELECT * FROM users WHERE email = ? AND id = ?",
      "SELECT 'it''s secret' -- for ada\nFROM t"                => "SELECT ? FROM t",
      "SELECT /* user=ada */ 1"                                 => "SELECT ?",
      "SELECT E'it\\'s secret', 2"                              => "SELECT ?, ?",
      "SELECT $$secret$$, $a$more 'secret'$a$"                  => "SELECT ?, ?",
      "SELECT \"name\" FROM \"users\" WHERE a = 0xBEEF"         => "SELECT \"name\" FROM \"users\" WHERE a = ?",
      "SELECT \"not a name\" FROM t"                            => "SELECT ? FROM t",
      "SELECT 'C:\\', 'secret'"                                 => "SELECT ?, ?",
      "SELECT 'a\\'secret\\'b'"                                 => "SELECT [statement withheld]",
      "SELECT 'unfinished secret"                               => "SELECT [statement withheld]",
    }.each do |sql, shape|
      it "is #{shape.inspect}" do
        Azu::QueryAnalysis.shape(sql).should eq shape
      end
    end

    it "reads statements of any length" do
      long = "ada ''lives'' " * 40_000
      {"'#{long}'", "E'#{long}'", "$$#{long}$$", "/*#{long}*/ 1", "(#{"1, " * 200_000}1)"}.each do |literal|
        shape = Azu::QueryAnalysis.shape("SELECT * FROM t WHERE a IN (1) AND b = #{literal}")
        shape.should start_with "SELECT * FROM t WHERE a IN (?) AND b ="
        shape.should_not contain "ada"
      end
      Azu::QueryAnalysis.normalize("SELECT 1 WHERE a IN (#{"1, " * 200_000}1)").should eq "SELECT ? WHERE a IN (?)"
    end

    it "takes double quotes for a text on MySQL" do
      Azu::QueryAnalysis.shape("SELECT * FROM users WHERE name = \"ada\"", "MySql").should eq "SELECT * FROM users WHERE name = ?"
    end
  end
end
