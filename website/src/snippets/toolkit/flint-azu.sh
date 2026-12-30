flint init --azu --server 203.0.113.10 --domain blog.example.com --image ghcr.io/acme/blog
# fill in REGISTRY_TOKEN in .flint/secrets.env, then commit
flint setup
flint deploy
