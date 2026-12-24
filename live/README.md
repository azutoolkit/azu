# Live check

Checks `azu/ai` and the assistant against a real model: in the library, and through a running server (the expense
approvals example). This branch is a test kit. It is not for review and does not land.

```bash
AI_API_KEY=... live/check.sh
```

In GitHub Actions `.github/workflows/live-check.yml` runs it on every push to this branch, with the repository secret `AI_API_KEY`.

It needs Crystal and `redis-server`, takes port 4555 (the server) and 6399 (a Redis of its own), and costs well under a
dollar with the default model. `AI_MODEL` and `AI_PROVIDER` work as in `docs/reference/api/ai.md`; what only Claude has
(thinking blocks, the cache) is then reported as not checked. The key is never printed, and the last check looks for it in the logs.

- `PASS`: as expected. "attempt 2 of 3" means the model did something else first; the lines below say what.
- `FAIL` with `wrong:` or an error class: azu, or the request it sent, is at fault.
- `FAIL` with only `not as hoped`: the model chose otherwise every time. Read what it said before blaming either side.
- Exit code 0: all passed. 1: something failed. 2: it could not be checked (no key, a refused key, no network).

The report is also in `live/out/report.txt`, the server's logs beside it (git-ignored).
