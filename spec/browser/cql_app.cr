# The app of cql_editor.cjs: the dev dashboard on the models of spec/fixtures/cql_runner, in a SQLite file of its own.
# Start it in the root of the repository, since the CQL Runner compiles those files:
#
#   crystal run spec/browser/cql_app.cr
require "file_utils"
require "sqlite3"
require "../../src/azu"
require "../../src/azu/dev"
ENV["CQL_RUNNER_DB"] ||= "sqlite3://#{File.tempname("azu-cql-app", ".db")}"
require "../fixtures/cql_runner/config"
require "../fixtures/cql_runner/schema"
require "../fixtures/cql_runner/models/**"

module CqlApp
  include Azu
  FIXTURES = "spec/fixtures/cql_runner"

  configure do |config|
    config.cql_runner.requires = ["#{FIXTURES}/config.cr", "#{FIXTURES}/schema.cr", "#{FIXTURES}/models/**"]
  end
end

at_exit { FileUtils.rm_rf(ENV["CQL_RUNNER_DB"].lchop("sqlite3://")) }
RunnerDB.build
ada = Person.create!(name: "Ada")
Zoo::Pet.create!(person_id: ada.id.not_nil!, nickname: "Rex")

CqlApp.start [Azu::Handler::DevDashboard.new] of HTTP::Handler
