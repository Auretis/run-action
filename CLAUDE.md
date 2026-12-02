# CLAUDE.md

Guidance for coding agents (and humans) working in this repository.

## What this is

`Auretis/run-action` is a public GitHub Action (composite) that installs the
`auretis` CLI with the hosted installer and runs `auretis run <slug>`, so a
workflow job passes or fails with the Auretis verdict. Customers use it as
`uses: Auretis/run-action@v1`.

- `action.yml`: inputs, outputs, the install steps (bash, and pwsh on
  Windows) and the run step.
- `scripts/run.sh`: runs the CLI, writes the `exit-code` and `run-url`
  outputs and the step summary, and exits with the CLI's exit code. On Linux
  and macOS it runs the CLI in the background and forwards SIGINT and
  SIGTERM to it (a cancelled job signals only the step's process, which
  action.yml `exec`s as run.sh), so the CLI can cancel its run.
- `.github/workflows/ci.yml`: lint (actionlint, shellcheck, zizmor), exit
  codes on Linux, macOS and Windows, signal forwarding (`test/signal.sh`,
  a stub CLI), a JUnit reporter check, and one real run in a dedicated prod
  project (never on pull requests).
- `.github/workflows/e2e-cancel.yml`: manual only. Cancels a real run's
  workflow and checks the server shows the run cancelled.
- `e2e/`: the tests that real run uses, as tests-as-code (`auretis lint` must
  pass from `e2e/`). On `main`, CI runs `auretis push` before running the
  suite `run-action-e2e`, without `--yes`: a plan that replaces, prunes or
  deletes anything fails the job for a human to push by hand. Keep the suite
  to one cheap case; every push to `main` and every tag runs it.
- `test/fixture/`: a config for a project that does not exist, used to check
  exit codes without starting a run, and a sample JUnit report.

## Rules

- **Never put `${{ ... }}` inside a `run:` script.** Pass inputs and contexts
  through `env:` and read them as variables. Interpolation lets an input
  inject shell code; zizmor fails CI on it.
- **The job fails exactly when the CLI does.** `run.sh` exits with the CLI's
  exit code; the exit-code table in the README and in `run.sh` must match
  `auretis run --help`. The CLI only ever adds exit codes, so a new one
  needs a new row here.
- `run-url` comes from the CLI's plain `Started <kind> "<name>" (<slug>):
  <link>` line. If the CLI changes that line, change `run.sh`.
- The token reaches the CLI only as `AURETIS_TOKEN`. Never on a command line,
  never printed.
- Pin every action to a full commit SHA with a `# vX.Y.Z` comment. Resolve
  the SHA through the GitHub commits API for the tag, never copy one from
  elsewhere. New releases wait 3 days (Dependabot cooldown).

## User-facing text

`action.yml` descriptions, the README, the step summary and every message
`run.sh` prints are customer-facing copy:

- No em dashes or en dashes; use a comma, period, colon or parentheses.
- Straight quotes, three dots rather than an ellipsis character, no emoji.

## Repository hygiene (this repository is public)

Everything committed, commit messages included, is public:

- No secrets, tokens or credentials, not even expired ones.
- No customer or prospect names, no internal hostnames or URLs, no links to
  private trackers or documents. Ticket IDs in commit subjects are fine.
- No business rationale. Technical rationale only.
- No references to other repositories or to company-wide policies. Explain
  a setting by this repository's own files ("matches dependabot.yml"), not
  by where the convention came from.

## Commits

Conventional Commits, `type(scope): subject (TICKET-NNN)`. Scopes: `action`
(action.yml, run.sh), `ci`, `docs`; omit for repo-wide changes.

## Releases

- Semver tags (`v1.0.0`, `v1.0.1`) never move once pushed.
- The major tag (`v1`) moves to the newest `v1.x.y`; it is the only tag that
  moves (the GitHub Actions convention, so `@v1` gets fixes).
- To release: tag `vX.Y.Z` on `main`, push it, move `vX` to the same commit,
  then create a GitHub release from the tag (the Marketplace listing is set
  there).
