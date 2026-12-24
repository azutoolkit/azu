azu new shop --type api --no-joobq --yes
cd shop
azu generate api_resource Product name:string price_cents:int32 --yes
azu db:setup      # creates the SQLite database, runs the migration
azu dev           # http://localhost:4000
