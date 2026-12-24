azu new crm --db postgresql --yes
cd crm
azu generate auth --social github --yes
azu generate job EmailReceipt order_id:int64 --yes
shards install   # fetches authly, added by --social
azu db:setup
azu dev
