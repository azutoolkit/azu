require "spec"

# What the docs tell an app to require has to be found where the app has azu: in `lib/azu`. Here, where azu is the program's own
# source, Crystal also finds a directory's main file at any depth, so an example that compiles here proves nothing about it.
private def found_as_shard?(path : String) : Bool
  inside = path.lchop("azu/")
  return true if File.exists?("src/azu/#{inside}.cr")
  !inside.includes?('/') && File.exists?("src/azu/#{inside}/#{inside}.cr")
end

describe "the paths that the docs require" do
  it "are found in an app that has azu as a shard" do
    documents = Dir.glob("docs/**/*.md") << "README.md"
    paths = documents.flat_map { |file| File.read(file).scan(/^\s*require "(azu\/[\w\/]+)"/m).map(&.[1]) }.uniq!

    paths.should contain "azu/dev/remote"
    paths.reject { |path| found_as_shard?(path) }.should be_empty
  end
end
