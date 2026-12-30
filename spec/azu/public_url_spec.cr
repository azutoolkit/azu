require "../spec_helper"

describe "Azu::Configuration#absolute_url" do
  it "starts at public_url, a path of its own included" do
    config = Azu::Configuration.new
    config.public_url = "https://example.com/app/"
    config.public_url.should eq("https://example.com/app")
    config.absolute_url("/users?page=2").should eq("https://example.com/app/users?page=2")
    config.absolute_url("https://cdn.example.com/a.css").should eq("https://cdn.example.com/a.css")
  end

  it "refuses what is not a path" do
    config = Azu::Configuration.new
    ["users", "javascript:alert(1)", ""].each { |path| expect_raises(ArgumentError, /starts with/) { config.absolute_url(path) } }
  end

  it "refuses an address that links cannot start with" do
    config = Azu::Configuration.new
    ["example.com", "ftp://example.com", "https://", "https://example.com?x=1", "https://example.com/#a", "https://user:secret@example.com"].each do |url|
      error = expect_raises(ArgumentError, /PUBLIC_URL/) { config.public_url = url }
      error.message.to_s.should_not contain("secret")
    end
  end

  it "is the local address in development, and asks for public_url in production" do
    config = Azu::Configuration.new
    config.port = 4321
    config.env = Azu::Environment::Development
    config.absolute_url("/x").should eq("http://localhost:4321/x")
    config.env = Azu::Environment::Production
    expect_raises(ArgumentError, /Set PUBLIC_URL/) { config.absolute_url("/x") }
  end

  it "answers for the current configuration" do
    config = Azu::Configuration.new
    config.public_url = "https://one.example.com"
    Azu.with_config(config) { Azu.absolute_url("/x") }.should eq("https://one.example.com/x")
  end
end
