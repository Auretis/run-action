# Run Auretis tests

A GitHub Action that runs an [Auretis](https://auretis.ai) regression, test
suite or test case, waits for the verdict, and fails the job when the tests do
not pass. Make the job a required status check and a pull request cannot merge
until its tests pass.

```yaml
- uses: actions/checkout@v7
- uses: Auretis/run-action@v1
  with:
    slug: checkout
    token: ${{ secrets.AURETIS_TOKEN }}
```

The action installs the `auretis` CLI (checksum verified) and runs
`auretis run <slug>`. Linux, macOS and Windows runners are supported.

## Before you start

- **The repository has an `auretis.config.yaml`.** `auretis init` creates it;
  the action finds it in `working-directory` or a parent directory, so check
  out the repository first.
- **The tests are pushed.** The action runs what your Auretis project holds,
  not the files in the checkout: push test changes with `auretis push`.
- **A token is in a repository secret.** Create an API token for the project
  in the Auretis dashboard (project settings, API tokens) and save it as a
  secret, such as `AURETIS_TOKEN`.

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `slug` | yes | | The slug of the regression, test suite or test case to run. |
| `token` | yes | | An Auretis API token for the project, from a secret. |
| `version` | no | `latest` | The CLI version to install, such as `v0.2.1`. |
| `timeout` | no | 1h | Stop waiting after this long, such as `30m` or `2h`. The run goes on. |
| `junit` | no | | Write a JUnit XML report of the finished run to this path. |
| `working-directory` | no | `.` | The directory to run from. |

## Outputs

| Output | Description |
|---|---|
| `exit-code` | The exit code of `auretis run` (see below). |
| `run-url` | The run's dashboard link, empty when no run started. |

## Exit codes

The step fails with the CLI's exit code, and the step summary says what it
means.

| Code | Meaning |
|---|---|
| 0 | The run passed. |
| 1 | The command failed: network, server, interrupted on Windows (the run's cancellation was requested), or the JUnit report could not be written. |
| 2 | Invalid input, or no test in the project has this slug. |
| 3 | The tests did not pass: a test case failed, or the run was cancelled or skipped. |
| 4 | Token problem: missing, invalid, revoked, for another project, or without permission. |
| 5 | `auretis.config.yaml` is invalid. |
| 6 | The server did not start the run: a run of these tests is in progress, the token is rate limited, or the tests cannot start. |
| 124 | Stopped waiting at `timeout`. The run goes on. |
| 130, 143 | Interrupted by SIGINT (130) or SIGTERM (143), such as a cancelled job: the run's cancellation was requested. CLI versions before these codes exit 1. |

To keep the job going after a failed run and decide yourself, set
`continue-on-error: true` on the step and read `steps.<id>.outputs.exit-code`.

## Cancelling the job

Cancelling the workflow run, or a newer push cancelling it through
`concurrency` with `cancel-in-progress: true`, cancels the Auretis run too.
The runner interrupts the step, the action passes the interrupt on to the
CLI, and the CLI asks the server to cancel the run, then exits with code 1.
The log ends with the outcome of that request. The action writes
`exit-code` and `run-url` after the CLI exits, but do not rely on a later
step reading them after a cancel: open the run from the log instead.

This needs CLI v0.3.0 or newer. Once v0.3.0 is released, the default
`version: latest` installs a CLI with this support; with an older pinned
`version`, a cancelled job leaves its run going on the server.

A job that hits `timeout-minutes` is cancelled the same way. To stop
waiting without cancelling the run, use the `timeout` input instead: the
step ends with code 124 and the run goes on.

## Test results in the pull request

`junit` writes a JUnit report that test reporter actions turn into a check
with the failed test cases:

```yaml
jobs:
  e2e:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      checks: write # the reporter creates a check
    steps:
      - uses: actions/checkout@v7
      - uses: Auretis/run-action@v1
        with:
          slug: checkout
          token: ${{ secrets.AURETIS_TOKEN }}
          junit: reports/auretis.xml
      - uses: mikepenz/action-junit-report@v6
        if: always()
        with:
          report_paths: reports/auretis.xml
```

Creating a check needs `checks: write`. In a workflow that keeps the token
read-only, set `annotate_only: true` on the reporter: it then annotates the
failed test cases without creating a check.

The report is written only when the run finishes. An old file at the path is
removed first, even when installing the CLI fails, so a report on disk is
always this run's.

## Pinning versions

- `@v1` gets every fix to the action; `@v1.0.0` (or a commit SHA) never
  changes.
- `version` pins the CLI. Without it the action installs the latest stable
  release, and the log shows which one.

## License

MIT. See [LICENSE](LICENSE).
