cat > .env.compose <<END
AUTHORITY_URL=http://localhost:4000
POSTGRES_PASSWORD=$(openssl rand -hex 16)
SESSION_SECRET=$(openssl rand -hex 32)
AUTHORITY_SECRETS_KEY=$(openssl rand -hex 32)
MAIL_URL=smtp://mailbox:1025?tls=none
END
docker compose --env-file .env.compose \
  --profile mailbox up -d --build
docker compose --env-file .env.compose exec server \
  ./authority accounts:create ada@example.com "Ada Lovelace"
