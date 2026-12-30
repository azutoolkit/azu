module Zoo
  class Pet
    include ::CQL::ActiveRecord::Model(Int64)
    db_context RunnerDB
    property person_id : Int64
    property nickname : String
    belongs_to :person, ::Person, foreign_key: :person_id
    scope :rexes, -> { where(nickname: "Rex") }

    def initialize(@person_id : Int64, @nickname : String)
    end
  end
end
