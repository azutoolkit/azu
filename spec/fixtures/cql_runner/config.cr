require "sqlite3"
require "../../../src/azu"
require "../../../src/azu/cql"

Azu::CQL.configure { |c| c.db = ENV["CQL_RUNNER_DB"] }
Azu::CQL.attach { RunnerDB }
