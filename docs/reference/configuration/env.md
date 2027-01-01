---
description: "The one place an application reads its environment: `.env` files, typed accessors and secrets."
---

# Azu::Env

`Azu::Env` is where an application reads its environment: it loads `.env` files, reads typed values and guards
secrets. It uses only the standard library, so `require "azu/env"` works on its own, and nothing happens when it is
required. Files are read only when you call `load` or `load_all`. It does not set Azu's options: those are read
by `Azu::Configuration` (see [Configuration options](options.md)).

```crystal
require "azu/env"

# Before `require "azu"`: Azu::CONFIG reads PORT, HOST and CRYSTAL_ENV when azu is required.
Azu::Env.load_all

require "azu"

Azu::Env.required("DATABASE_URL", "CSRF_SECRET")
port = Azu::Env.int("PORT", 4000)
csrf_secret = Azu::Env.secret("CSRF_SECRET")
```

## API

### Loading files

| Call | What it does |
| --- | --- |
| `Azu::Env.load(path = ".env", override = false, unsafe = false)` | Reads one file; returns the names it set. A missing file is not an error. |
| `Azu::Env.load_all(dir = ".", override = false, unsafe = false)` | Reads `.env`, `.env.<CRYSTAL_ENV>` and `.env.local` from `dir`. |
| `Azu::Env.parse(source, origin = "(string)")` | Parses text into a `Hash(String, String)` and touches nothing else. `origin` is the file name errors give. |
| `Azu::Env.assign(source, name, value, origin = "(string)")` | The text of a file with `name` set to `value`, in place or on a new last line; writes nothing. |
| `Azu::Env.from_file?(name)` | Whether the variable got its value from a file and not from the process environment. |

Precedence, highest first:

1. the process environment (a variable the process already has, even an empty one, is never replaced)
2. `.env.local` (your machine; keep it out of git)
3. `.env.<CRYSTAL_ENV>` (`.env.production`, `.env.test`, ...; `development` when `CRYSTAL_ENV` is unset)
4. `.env`

So a container that injects real values is unaffected by a `.env` baked into the image. `override: true`
makes the file win over the process environment; use it in tooling, not in an application.
`CRYSTAL_ENV` itself may be set in `.env` or `.env.local`; the process value wins unless it is blank (blank counts as
unset for `CRYSTAL_ENV`, as `Env.environment` treats it).

### Reading values

A blank value counts as unset.

| Call | Returns |
| --- | --- |
| `fetch?(name)` | `String?` |
| `fetch(name)` / `fetch(name, default)` | `String`; without a default raises `MissingError` |
| `bool(name)` / `bool(name, default)` | `Bool`, from `true/false/1/0/yes/no/on/off/t/f/y/n` in any case |
| `int(name)` / `int(name, default)` | `Int32` |
| `url(name)` / `url(name, default)` | `URI` (needs a scheme) |
| `environment` / `production?` | `CRYSTAL_ENV` lowercased, `development` when unset |

Errors name the variable and never its value: `PORT is not an integer`, `DATABASE_URL is not a URL`.

### Boot checks and secrets

`Azu::Env.required(*names)` raises one `Azu::Env::MissingError` listing every missing name
(`DATABASE_URL, CSRF_SECRET are not set`); `error.names` has them as an array.

`Azu::Env.secret(name)` is the guard the generated applications use: the variable when set; a random value
outside the strict environments (the same value for the life of the process, so two readers of one name agree); an
`Azu::Env::MissingError` (`CSRF_SECRET is not set`) in one of them. `Azu::Env.generated_secrets` lists the names that run on
a random value.

`Azu::Env.require_at_boot(*names)` registers the variables the application cannot run without
(`SESSION_SECRET`, `DATABASE_URL`, ...): `Azu::App#start` checks them before it binds (`Configuration#check_boot`,
also callable on its own) and raises one `MissingError` naming every missing one in a strict environment, or logs
them as a warning elsewhere, so a deployment that forgot a variable fails at boot and not on the first request that
needs it. `Azu::Env.required_at_boot` lists them; `check_required_at_boot!(strict)` is the check itself.

```crystal
require "azu"

Azu::Env.require_at_boot("SESSION_SECRET", "DATABASE_URL")
```

Databases and Redis servers are better [declared](infrastructure.md): that registers the variable too, and says what kind
of address belongs in it.

{% hint style="warning" %}
**The random fallback is per process.** Two processes, or one process after a restart, get different values, so signed
cookies, CSRF tokens and sessions stop validating. `secret` logs one warning per name when it falls back; set the
variable in `.env` in development.
{% endhint %}

{% hint style="warning" %}
**`production` and `staging` are strict by default.** `AZU_STRICT_ENVS=production,staging,preview` or
`Azu::Env.strict_environments = [...]` replaces the list (`nil` restores the default); `Azu::Env.strict?(name)` tells
whether a name is in it. Inside an application the rule is `Azu.strict_environment?`: strict when `CRYSTAL_ENV` is,
or when the configuration's `env` is (an app that sets `config.env = Production` in code is strict too), and it is
what `Handler::CSRF`, `Spark` and the boot checks ask. Standing alone (`require "azu/env"`), `Env.secret` judges
`CRYSTAL_ENV`.
{% endhint %}

```crystal
require "azu"

Azu::Handler::CSRF.configure do |csrf|
  csrf.secret_key = Azu::Env.secret("CSRF_SECRET")
end
```

### Logging

`Azu::Env.redact(name, value)` returns `[FILTERED]` for names that look like secrets (`SECRET`, `PASSWORD`,
`PASSPHRASE`, `PASSCODE`, `TOKEN`, `JWT`, `CSRF`, `PRIVATE`, `CREDENTIAL`, `*KEY`, `COOKIE`, `AUTH`, `DSN`, `SALT`, `SIGNING`, `*_SESSION`,
`PASS`, `PIN`, ...). In any other value it hides the password inside a URL and the query parameters whose names look like secrets;
`Azu::Env.redact_url(value)` does only that, and `Azu::Env.redacted(hash)` does `redact` for a hash. Use them whenever you print variables.

## Behavior

### File format

```
# comment
KEY=value
export OTHER=value            # an export prefix is accepted
SPACED = value # a comment after whitespace ends a bare value
QUOTED="line one\nline two"   # \n \t \r \" \\ are unescaped, other backslashes stay as written
LITERAL='no $expansion \n'    # single quotes are literal
MULTI="first
second"                       # quoted values may span lines
```

`$VAR`, `${VAR}`, backticks and `$(...)` are ordinary characters: there is no interpolation and nothing is
executed. A malformed line raises `Azu::Env::ParseError` naming the file and line (never the text), and **one bad
line fails the whole file**: it sets nothing. A file larger than 1 MB is refused. Paths in values (such as
`sqlite3://./db/app.db`) are relative to the process's working directory, not to the file.

### Trust

An application loads its own `.env`, so the file is trusted for its own settings, but a copied or cloned file must not
be able to change how processes start or how the toolchain, TLS and proxies behave. `load` and `load_all` therefore
**skip, with a warning naming the variable (never the value)**, these names (case-insensitive; the same set as the
`azu` CLI's `AzuCLI::DotEnv`, except the CLI's own `AZU_OUTPUT_PATH` and `AZU_TEMPLATES_PATH`):

| Family | Names |
| --- | --- |
| Loader and process start | `LD_*`, `DYLD_*`, `PATH`, `SHELL`, `SHELLOPTS`, `IFS`, `BASH_ENV`, `ENV`, `PS4`, `PROMPT_COMMAND`, `CDPATH`, `GLOBIGNORE`, `GLIBC_TUNABLES`, `GCONV_PATH`, `LOCPATH`, `NLSPATH`, `MALLOC_*`, `ARGV0`, `_` |
| Identity and directories | `HOME`, `USER`, `LOGNAME`, `PWD`, `OLDPWD`, `USERPROFILE`, `TMPDIR`, `XDG_*` |
| Crystal and its tools | `CRYSTAL_*` (except `CRYSTAL_ENV` and `CRYSTAL_LOG_*`), `SHARDS_*`, `GIT_*`, `DOCKER_*`, `COMPOSE_*`, `SSH_*`, `PKG_CONFIG*` |
| Compilers and linkers | `CC`, `CXX`, `CPP`, `AR`, `AS`, `LD`, `LIBS`, `LDLIBS`, any name ending in `FLAGS` (`CFLAGS`, `LDFLAGS`, `GOFLAGS`, ...), `MAKEFLAGS`, `COMPILER_PATH`, `GCC_EXEC_PREFIX`, `CPATH`, `C_INCLUDE_PATH`, `CPLUS_INCLUDE_PATH`, `OBJC_INCLUDE_PATH`, `LIBRARY_PATH`, `SDKROOT`, `DEVELOPER_DIR` |
| TLS, proxies, resolver | `SSL_CERT_FILE`, `SSL_CERT_DIR`, `OPENSSL_CONF`, `OPENSSL_MODULES`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`, `NODE_EXTRA_CA_CERTS`, `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`, `FTP_PROXY`, `CURL_HOME`, `WGETRC`, `HOSTALIASES`, `LOCALDOMAIN`, `RES_OPTIONS` |
| Other runtimes and package managers | `PYTHON*`, `PERL5*`, `PERLLIB`, `PERLIO`, `RUBY*`, `RUBYOPT`, `LUA_PATH`, `LUA_CPATH`, `NODE_OPTIONS`, `JAVA_TOOL_OPTIONS`, `_JAVA_OPTIONS`, `CLASSPATH`, `GEM_HOME`, `GEM_PATH`, `BUNDLE_*`, `NPM_CONFIG_*`, `HOMEBREW_*`, `GOPROXY`, `CARGO_*`, `RUSTC_WRAPPER`, `EDITOR`, `VISUAL`, `PAGER`, `BROWSER` |
| Terminal, locale, time zone | `TERMINFO`, `TERMINFO_DIRS`, `TERMCAP`, `MANPATH`, `LANG`, `LANGUAGE`, `LC_*`, `LOCALE_ARCHIVE`, `TZ`, `TZDIR` |

Pass `unsafe: true` to load them anyway; set them in the real environment otherwise. The `azu` CLI applies the same
list to the `.env` of whatever project you run it in, and never lets a file override the real environment.

{% hint style="warning" %}
**Watch the pattern names.** `*FLAGS` matches every name that ends in `FLAGS`, so application settings called
`FEATURE_FLAGS`, `LOG_FLAGS` or `MY_CFLAGS` are skipped too; rename them (for example `FEATURES`). The same goes for
`PYTHON*`, `RUBY*`, `XDG_*`, `BUNDLE_*`, `CARGO_*` and the other starred families.
{% endhint %}

The warning is logged by `Log.for("azu.env")` at `warn` level, so it only shows once logging is configured. It is not
written when the real environment already has the name (the file could not override it anyway).

`LANG`, `LC_*` and `TZ` are on the list although an application may well want them in its own `.env`: they change how
every library in the process (and every child process) formats and parses text and times, and the CLI and the app
agreeing on one list matters more than the convenience. Set them in the real environment (the container, systemd, the
shell), or load the file with `unsafe: true` when you know the file is yours. Per-request time zones and locales belong
in the application (`Azu::Helpers::I18n`, `Time::Location`), not in the process environment.

### What Azu reads through it

`Azu::Configuration` reads `PORT`, `HOST`, `SERVER_THREADS`, `PUBLIC_URL`, `CRYSTAL_ENV`, `AZU_CQL_DRIVER` and `DATABASE_URL`
(the deprecated `config.database.uri`) with `Env`, so an invalid `PORT` fails with a message naming it. The generated
applications of `azu new` load `.env` at boot and read `CSRF_SECRET` / `SESSION_SECRET` with `Env.secret`.

## See also

- [Configuration options](options.md)
- [Environments](environments.md)
- [Configure production](../../how-to/deployment/configure-production.md)
