require "../../spec_helper"
require "../../../src/azu/native/native"
require "file_utils"

private NAMES = %w(CRYSTAL_ENV DATABASE_URL SPEC_SECRET AZU_NATIVE_SOCKET AZU_NATIVE_DATA AZU_NATIVE_DEV)

# Runs the block as an installed app with an empty data folder, then puts the environment back.
private def installed(&)
  before = NAMES.map { |name| {name, ENV[name]?} }
  data = File.tempname("azu native")
  ENV["AZU_NATIVE_SOCKET"] = "/unused/app.sock"
  ENV["AZU_NATIVE_DATA"] = data
  ENV.delete("AZU_NATIVE_DEV")
  yield data
ensure
  before.try &.each { |name, value| ENV[name] = value }
  Azu::Native.person_environment = nil
  FileUtils.rm_rf(data) if data
end

describe "Azu::Native.boot" do
  it "does nothing outside the desktop shell" do
    installed do |data|
      ENV.delete("AZU_NATIVE_SOCKET")
      Azu::Native.boot(secrets: ["SPEC_SECRET"])
      Dir.exists?(data).should be_false
      ENV["SPEC_SECRET"]?.should be_nil
    end
  end

  it "makes the data folder and the secrets once, for this user only" do
    installed do |data|
      Azu::Native.boot(secrets: ["SPEC_SECRET"])
      first = ENV["SPEC_SECRET"]
      first.size.should eq 64
      File.info(data).permissions.value.should eq 0o700
      File.info("#{data}/secrets.json").permissions.value.should eq 0o600

      ENV.delete("SPEC_SECRET")
      Azu::Native.boot(secrets: ["SPEC_SECRET"])
      ENV["SPEC_SECRET"].should eq first
      Dir.children(data).should eq ["secrets.json"]
    end
  end

  it "ignores the database and secrets of the environment it was started in" do
    installed do |data|
      ENV["DATABASE_URL"] = "postgres://elsewhere/db"
      ENV["SPEC_SECRET"] = "exported"
      Azu::Native.boot(secrets: ["SPEC_SECRET"])
      URI.decode(ENV["DATABASE_URL"]).should eq "sqlite3://#{data}/app.db"
      ENV["DATABASE_URL"].should_not contain(' ')
      ENV["SPEC_SECRET"].should_not eq "exported"
      ENV["CRYSTAL_ENV"].should eq "production"
    end
  end

  it "keeps the project's own values in development" do
    installed do
      ENV["AZU_NATIVE_DEV"] = "true"
      ENV["DATABASE_URL"] = "sqlite3://./db/dev.db"
      Azu::Native.boot(secrets: ["SPEC_SECRET"])
      ENV["DATABASE_URL"].should eq "sqlite3://./db/dev.db"
      ENV["SPEC_SECRET"]?.should be_nil
    end
  end

  it "keeps the person's environment apart from the app's, for the programs the app starts" do
    installed do
      ENV["DATABASE_URL"] = "postgres://the-persons-own/db"
      ENV.delete("CRYSTAL_ENV")
      Azu::Native.boot(secrets: ["SPEC_SECRET"])
      theirs = Azu::Native.person_environment
      theirs["DATABASE_URL"].should eq "postgres://the-persons-own/db"
      theirs["PATH"].should eq ENV["PATH"]
      theirs.has_key?("SPEC_SECRET").should be_false
      theirs.has_key?("CRYSTAL_ENV").should be_false
      theirs.keys.select(&.starts_with?("AZU_NATIVE_")).should be_empty
    end
  end

  it "does not replace secrets it cannot read" do
    installed do |data|
      Dir.mkdir_p(data)
      File.write("#{data}/secrets.json", "{broken")
      expect_raises(Azu::Native::Error, /cannot be read/) { Azu::Native.boot(secrets: ["SPEC_SECRET"]) }
      File.read("#{data}/secrets.json").should eq "{broken"
    end
  end

  it "takes a file name for the database, not a path" do
    installed do
      expect_raises(ArgumentError, /file name/) { Azu::Native.boot(database: "../app.db") }
    end
  end
end
