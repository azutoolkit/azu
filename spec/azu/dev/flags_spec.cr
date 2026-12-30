require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../../src/azu/features"

private def in_project(place : Bool = true, &)
  dir = File.tempname("azu-flags")
  Dir.mkdir_p(place ? File.join(dir, "src/initializers") : dir)
  yield dir, File.join(dir, Azu::Dev::Flags::FILE)
ensure
  FileUtils.rm_rf(dir) if dir
end

private def with_registry(&)
  Azu.with_config(Azu::Configuration.new) { yield }
end

describe Azu::Dev::Flags do
  it "defines the flag now and in the source" do
    in_project do |dir, file|
      with_registry do
        flags = Azu::Dev::Flags.new(dir)
        flags.create("new_checkout").should contain "in src/initializers/features.cr"
        flags.create("beta", default: true, percentage: 10, description: %(say "hi" \#{exit})).should contain "beta is defined"
        Azu::Features.active?(:beta, for: 1).should eq Azu::Features::Registry.bucket("beta", "1") < 10
        source = File.read(file)
        source.should contain %(require "azu/features"\n)
        source.should end_with %(Azu::Features.define :new_checkout\nAzu::Features.define :beta, default: true, percentage: 10, description: "say \\"hi\\" \\\#{exit}"\n)
      end
    end
  end

  it "refuses a taken name, in the app or in the file, and leaves the file alone" do
    in_project do |dir, file|
      File.write(file, %(require "azu/features"\nAzu::Features.define(:in_file)\n# define :commented\n))
      with_registry do
        flags = Azu::Dev::Flags.new(dir)
        Azu::Features.define :in_app
        expect_raises(Azu::Dev::Flags::Refused, "already defined") { flags.create("in_app") }
        expect_raises(Azu::Dev::Flags::Refused, "already defined in src") { flags.create("in_file") }
        File.read(file).should end_with "# define :commented\n"
        flags.create("commented")
        File.read(file).should end_with "Azu::Features.define :commented\n"
      end
    end
  end

  it "refuses what is no name, rollout or description" do
    in_project do |dir, file|
      flags = Azu::Dev::Flags.new(dir)
      ["", "Big", "1a", "a b", "a\nsystem(1)", "a;b"].each { |name| expect_raises(Azu::Dev::Flags::Refused, "named with") { flags.create(name) } }
      expect_raises(Azu::Dev::Flags::Refused, "0 to 100") { flags.create("a", percentage: 101) }
      expect_raises(Azu::Dev::Flags::Refused, "at most") { flags.create("a", description: "x" * 201) }
      File.exists?(file).should be_false
    end
  end

  it "says what to add where there is no place for initializers" do
    in_project(place: false) do |dir, file|
      with_registry do
        Azu::Dev::Flags.new(dir).create("loose").should contain "To keep it, add: Azu::Features.define :loose"
        Azu::Features.active?(:loose).should be_false
        expect_raises(Azu::Dev::Flags::Refused, "does not load azu/features") { Azu::Dev::Flags.new(dir, control: nil).create("other") }
        Dir.exists?(File.dirname(file)).should be_false
      end
    end
  end

  it "waits for the next build when the app does not load azu/features" do
    in_project { |dir, _| Azu::Dev::Flags.new(dir, control: nil).create("later").should contain "once the app is built again" }
  end
end
