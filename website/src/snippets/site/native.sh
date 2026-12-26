azu new notes --native   # pages, SQLite and a window
cd notes && npm install
azu db:setup
azu dev --native         # the app in its window
azu native:build         # .deb, or .app and .dmg
