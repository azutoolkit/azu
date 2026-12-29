# Contributing to Azu

Thanks for taking a look. Bug reports, docs fixes and pull requests are all welcome, and small ones are fine.

## Where to start

- **Issues labelled [good first issue](https://github.com/azutoolkit/azu/labels/good%20first%20issue)** are scoped to be done in an evening.
- **Docs.** If an example in `docs/` didn't work for you, or a page left you guessing, that is worth an issue or a pull request on its own.
- **Questions and design ideas** go to the [Azu Discord](https://discord.gg/Br2GMGpnbH). Bugs still go in an issue so they don't get lost in chat.
- **Security problems** go privately, as [SECURITY.md](SECURITY.md) describes, never in a public issue.

## Making a change

1. Set up a checkout as [development setup](docs/contributing/setup.md) describes: fork, clone, `shards install`.
2. Follow the [code standards](docs/contributing/standards.md), and [the docs style guide](docs/contributing/docs-style.md) for documentation.
3. Before you push, run:

   ```bash
   crystal spec
   crystal tool format --check src spec
   ```

4. Open a pull request against `master` that says what changed and why. If it changes behaviour, add or update a spec. If it breaks something that worked, add it to [breaking changes](docs/reference/breaking-changes.md).

Code changes merged to `master` are released automatically once CI passes, so keep each pull request to one change.

## Code of conduct

Everyone taking part is expected to follow the [code of conduct](CODE_OF_CONDUCT.md).
