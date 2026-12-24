shards install
cp .env.development.example .env
# set DATABASE_URL and NORTHSTAR_SECRET in .env, then
shards build
bin/northstar migrate
bin/northstar serve   # http://127.0.0.1:4000
bin/northstar work    # in a second terminal
