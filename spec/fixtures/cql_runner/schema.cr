RunnerDB = Azu::CQL.schema :runner_db do
  table :people do
    primary :id, Int64
    column :name, String
  end

  table :pets do
    primary :id, Int64
    column :person_id, Int64
    column :nickname, String
  end
end
