require "../../spec_helper"
require "./mock_store"

private def with_env(vars : Hash(String, String?), & : ->) : Nil
  before = vars.keys.to_h { |name| {name, ENV[name]?} }
  vars.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try &.each { |name, value| ENV[name] = value }
end

private AWS = {"AWS_ACCESS_KEY_ID" => "AKID", "AWS_SECRET_ACCESS_KEY" => "s3cret", "AWS_REGION" => nil} of String => String?

private def service_from(url : String?) : Azu::Storage::Service
  Azu::Storage::Configuration.service_from(url)
end

describe Azu::Storage::Configuration do
  it "reads STORAGE_URL" do
    service_from(nil).should be_a(Azu::Storage::Service::Memory)
    service_from("memory:").should be_a(Azu::Storage::Service::Memory)
    service_from("disk:storage").as(Azu::Storage::Service::Disk).root.should eq(File.expand_path("storage"))
    service_from("disk:///var/lib/app").as(Azu::Storage::Service::Disk).root.should eq("/var/lib/app")
    with_env(AWS) do
      service_from("s3://photos?region=auto&endpoint=https://account.r2.cloudflarestorage.com").as(Azu::Storage::Service::S3).bucket.should eq("photos")
    end
    with_env({"GOOGLE_CREDENTIALS" => {client_email: "a@b.example", private_key: TestKey.pem}.to_json} of String => String?) do
      service_from("gcs://photos").as(Azu::Storage::Service::GCS).bucket.should eq("photos")
    end
  end

  it "says what is wrong with it, without repeating it" do
    with_env(AWS) do
      {"s3://photos" => "needs a region", "s3://photos?region=auto&secret=hunter2" => "takes region and endpoint, not secret",
       "s3://?region=auto" => "bucket", "disk:" => "needs a directory", "ftp://hunter2" => "starts with disk:, s3://"}.each do |url, message|
        error = expect_raises(Azu::Configuration::BootError, message) { service_from(url) }
        error.message.to_s.should start_with("STORAGE_URL: ")
        error.message.to_s.should_not contain("hunter2")
      end
    end
    with_env({"GOOGLE_CREDENTIALS" => %({"client_email":"a","private_key":"hunter2"}), "GOOGLE_APPLICATION_CREDENTIALS" => nil} of String => String?) do
      error = expect_raises(Azu::Configuration::BootError, "not an unencrypted PEM key") { service_from("gcs://photos") }
      error.message.to_s.should_not contain("hunter2")
    end
    with_env({"GOOGLE_CREDENTIALS" => nil, "GOOGLE_APPLICATION_CREDENTIALS" => nil} of String => String?) do
      expect_raises(Azu::Configuration::BootError, "GOOGLE_APPLICATION_CREDENTIALS") { service_from("gcs://photos") }
    end
  end

  it "knows more than one service by name" do
    config = Azu::Storage::Configuration.new
    archive = Azu::Storage::Service::Memory.new
    archive.name = "archive"
    config.add(archive)
    config["archive"].should be(archive)
    config["memory"].should be(config.service)
    config["other"]?.should be_nil
    expect_raises(Azu::Storage::ServiceError, "no storage service with this name") { config["other"] }
  end

  it "refuses to boot where uploads would be lost" do
    with_env({"STORAGE_URL" => nil} of String => String?) do
      expect_raises(Azu::Configuration::BootError, "would be lost") { Azu::Storage::Configuration.new.check_boot!(strict: true) }
      Azu::Storage::Configuration.new.check_boot!(strict: false)
      chosen = Azu::Storage::Configuration.new
      chosen.service = Azu::Storage::Service::Disk.new("/var/lib/app")
      chosen.check_boot!(strict: true)
      chosen.service = Azu::Storage::Service::Memory.new
      expect_raises(Azu::Configuration::BootError, "would be lost") { chosen.check_boot!(strict: true) }
    end
    with_env({"STORAGE_URL" => "disk:/var/lib/app"} of String => String?) { Azu::Storage::Configuration.new.check_boot!(strict: true) }
  end

  it "belongs to one app" do
    one, two = Azu::Configuration.new, Azu::Configuration.new
    one.storage.service.should_not be(two.storage.service)
  end
end

describe Azu::Storage do
  it "makes keys every service takes" do
    keys = Array.new(200) { Azu::Storage.generate_key }
    keys.uniq.size.should eq(200)
    keys.all?(&.matches?(/\A[a-z0-9]{28}\z/)).should be_true
  end

  it "writes a disposition a file name cannot leave" do
    header = Azu::Storage.content_disposition("attachment", %(a"; x=y\r\nSet-Cookie: a=b;*'.html))
    header.should_not match(/[\r\n]/)
    header.count('"').should eq(2)
    header.should end_with("filename*=UTF-8''a%22%3B%20x%3Dy%0D%0ASet-Cookie%3A%20a%3Db%3B%2A%27.html")
    expect_raises(ArgumentError) { Azu::Storage.content_disposition("inline; x", "a") }
  end
end
