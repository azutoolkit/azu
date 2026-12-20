azu context --json    # this project, read from its files: nothing is compiled or run
azu commands --json   # every command, option and generator: the CLI as data
azu routes --json     # the routes with their request and response types
azu doctor --json     # Crystal, shards, database, env, port

# the toolkit as MCP tools, for a client that speaks MCP
azu mcp serve --config /absolute/path/to/config.yml
