require "sqlite3"
require "azu"
require "azu/cql"

AppDB = Azu::CQL.schema :app, "sqlite3://./bridge_example.db" do
  table :people do
    primary :id, Int64
    column :name, String
    column :email, String
    column :bio, String, null: true
    column :created_at, Time, null: true
  end
end

class Person
  include CQL::ActiveRecord::Model(Int64)
  include Azu::CQL::FromRequest # Person.from_request(request)
  db_context AppDB, :people

  property name : String
  property email : String
  property bio : String?
  property created_at : Time?

  validate name, presence: true, size: 2..20
  validate email, presence: true, match: /@/

  def initialize(@name : String, @email : String)
  end
end
