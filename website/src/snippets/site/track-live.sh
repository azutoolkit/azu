azu new board --no-joobq --yes
cd board
azu generate scaffold Product name:string price_cents:int32 active:bool --spark --yes
azu db:setup
azu dev           # open http://localhost:4000/products in two windows
