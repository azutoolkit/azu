RunnerDB = Azu::CQL.schema :runner_db do
  table :people do
    primary :id, Int64
    column :name, String
  end
end
