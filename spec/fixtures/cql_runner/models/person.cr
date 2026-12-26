class Person
  include ::CQL::ActiveRecord::Model(Int64)
  db_context RunnerDB, :people
  property name : String

  def initialize(@name : String)
  end
end
