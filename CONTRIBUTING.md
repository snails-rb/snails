# Contributing to Snails

Thanks for taking the time to improve Snails. Bug reports, focused pull requests, and documentation fixes are all welcome.

## Before you open an issue

- Search existing issues first.
- For a bug, use the bug report template and include `snails --version`, the OS, the command you ran, the output, and a minimal reproduction.
- For a feature, open an issue before writing the implementation. The public API is stable, and scope is discussed before code.
- Redact tokens, keys, passwords, and private data from logs and pasted output.

## Development checks

The public repository checks are shell scripts under `scripts/`:

```sh
bash scripts/test-runtime.sh
bash scripts/test-cli.sh
bash scripts/test-migrate.sh
```

The scripts materialize the pinned spinel toolchain themselves; a global `spinel` install is not required. The CI workflow in `.github/workflows/ci.yml` is the authoritative gate. Platform coverage and the PostgreSQL core/app regressions run in `platform-ci.yml` after merge; the PR gate includes the pg app e2e canary.

The three checks above are a quick subset; the change decides the relevant scripts.

While iterating on the core, name the case files that cover the change:

```sh
bash scripts/test-runtime.sh test/foo_test.rb
```

The runner compiles only the named files and reuses the selected bundle on the next run. The full `bash scripts/test-runtime.sh` is not a pre-PR requirement; the PR CI's core harness runs the full sqlite gate. Run the full script locally only when the selection cannot represent the change (the test runner itself, a shared fixture that spans many cases) or to reproduce a CI full-gate failure.

The PR's app e2e jobs run `bash scripts/test-new.sh --only=demo` and `--only=pg` for generated apps. Run either locally only to debug an e2e failure or when changing the e2e path itself — a green PR app e2e job is the routine check, not a reason to repeat it locally.

Ubuntu runner labels are pinned to the current LTS (`ubuntu-26.04`, `ubuntu-26.04-arm`) instead of `ubuntu-latest`. The `-latest` label moves to a new OS on GitHub's schedule, so a runner migration here is a deliberate PR.

For a change to the manual only, keep the examples and links valid and run any command a chapter tells the reader to run. Do not invent output.

## Pull requests

- Work on a short-lived branch and open a pull request against `main`. Do not push directly to `main`.
- Keep one change focused. A bug fix and an unrelated refactor belong in separate PRs.
- Write a title that names the change, in sentence case, with no `type:` prefix: `Drop the remote plan`, not `feat: drop the remote plan`.
- In the body, say what changed, why, and how you verified it. If the change is docs-only, say so.
- Manual chapters live in `manual/`; the published site is a synced copy. Edit the source chapter, not the site copy.

## Code and docs

- Code, tests, scripts, comments, and CLI output are English.
- Follow the existing structure and naming. A new abstraction needs a reason, not just a preference.
- Do not add a runtime dependency for a small convenience. Snails compiles app and framework into one binary.
- Keep public behavior documented in `manual/` when it changes.

## License

By contributing, you agree that your contribution is licensed under the MIT License in [`LICENSE`](LICENSE).
