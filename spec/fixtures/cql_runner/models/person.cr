class Person
  include ::CQL::ActiveRecord::Model(Int64)
  db_context RunnerDB, :people
  property name : String
  has_many :pets, Zoo::Pet, foreign_key: :person_id

  def initialize(@name : String)
  end
end
