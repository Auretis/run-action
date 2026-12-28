#!/usr/bin/env bash
# Runs `auretis run` for the action: streams its output to the log, writes
# the exit-code and run-url outputs and a step summary, and exits with the
# CLI's exit code, so the job fails exactly when the tests did not pass.
#
# Every input arrives as an environment variable (see action.yml), never
# pasted into this script.
set -uo pipefail

slug="${INPUT_SLUG:-}"
timeout="${INPUT_TIMEOUT:-}"
junit="${INPUT_JUNIT:-}"
workdir="${INPUT_WORKING_DIRECTORY:-.}"

output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  fi
}

summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '%s\n' "$@" >>"$GITHUB_STEP_SUMMARY"
  fi
}

# A secret is masked already; this also masks a token passed another way.
if [ -n "${AURETIS_TOKEN:-}" ]; then
  echo "::add-mask::${AURETIS_TOKEN}"
fi

if ! cd "$workdir"; then
  echo "Error: working-directory \"$workdir\" does not exist; check the input, and that actions/checkout ran first" >&2
  output exit-code 1
  exit 1
fi

args=(run "$slug")
if [ -n "$timeout" ]; then
  args+=(--timeout "$timeout")
fi
if [ -n "$junit" ]; then
  args+=(--junit "$junit")
fi

tmp="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/auretis-run.XXXXXX")" || {
  echo "Error: could not create a temporary directory" >&2
  output exit-code 1
  exit 1
}
log="$tmp/log"

# Waits for one child and sets code to its exit status. A trapped signal
# makes `wait` return early with 128+n, so it waits again while the child
# runs. Once it is gone, one more `wait` returns its real status: bash keeps
# the status of a child it reaped while a trap ran. That `wait` answers 127
# when the status was already collected, and code then stays as it is.
wait_for() {
  local again
  while :; do
    wait "$1"
    code=$?
    if ! kill -0 "$1" 2>/dev/null; then
      wait "$1"
      again=$?
      if [ "$again" -ne 127 ]; then
        code=$again
      fi
      return 0
    fi
  done
}

# stdout and stderr go to one place so the log keeps their order; the CLI
# writes plain text in CI (progress on stderr, the verdict on stdout).
if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
  # Windows: cancelling the job sends Ctrl-C to every process on the
  # console, the CLI included, so a plain pipeline is enough. Forwarding it
  # here as well would make it the CLI's second signal.
  auretis "${args[@]}" 2>&1 | tee "$log"
  code=${PIPESTATUS[0]}
else
  # Linux and macOS: cancelling the job signals only this script's process
  # (action.yml execs it as the step's own process): SIGINT, then SIGTERM.
  # A foreground child would never see either, so the CLI runs in the
  # background and the traps forward each signal to the CLI alone. The CLI
  # answers the first one by cancelling its run and exiting. A background
  # job starts with SIGINT ignored until the CLI installs its handler, so a
  # SIGINT in its first moments is lost; the runner's SIGTERM 7.5s later
  # then does the cancel.
  #
  # The output goes through a named pipe to tee, not through a pipeline or
  # >(...), so this script holds tee's PID and waits for it: the log is
  # complete before it is read below. This script opens the pipe's write end
  # itself (fd 3) and the CLI inherits it, so tee is never left waiting for
  # a writer that never comes, even when the CLI dies before it starts.
  # tee gets end of file once the CLI has exited and fd 3 is closed. tee
  # runs as a background job, which starts with SIGINT ignored and gets no
  # SIGTERM from the runner, so it stays to copy the CLI's last lines after
  # a cancel.
  fifo="$tmp/output"
  if ! mkfifo "$fifo"; then
    echo "Error: could not create a named pipe in $tmp" >&2
    output exit-code 1
    rm -rf "$tmp"
    exit 1
  fi
  pid=""
  pending=""
  # shellcheck disable=SC2329 # called from the traps below
  forward() {
    if [ -n "$pid" ]; then
      kill -s "$1" "$pid" 2>/dev/null
    else
      pending="$1"
    fi
  }
  trap 'forward INT' INT
  trap 'forward TERM' TERM
  tee "$log" <"$fifo" &
  tee_pid=$!
  # Opening a named pipe waits for the other end: this returns once tee has
  # opened it for reading.
  exec 3>"$fifo"
  auretis "${args[@]}" >&3 2>&1 3>&- &
  pid=$!
  if [ -n "$pending" ]; then
    kill -s "$pending" "$pid" 2>/dev/null
  fi
  wait_for "$pid"
  cli_code=$code
  # The CLI is gone: from here on a late signal must not stop this script
  # before it writes the outputs and the summary and cleans up.
  trap '' INT TERM
  exec 3>&-
  wait_for "$tee_pid"
  code=$cli_code
fi
output exit-code "$code"

# The dashboard link is the last field of the "Started <kind> "<name>"
# (<slug>): <link>" line, printed once the run is first read.
url="$(grep '^Started ' "$log" | head -n 1 | awk '{print $NF}' | tr -d '\r')"
case "$url" in
https://*) ;;
*) url="" ;;
esac
output run-url "$url"

case "$code" in
0) result="passed" meaning="The run passed." ;;
1) result="error" meaning="The command failed: network, server, interrupted on Windows (the run's cancellation was requested), or the JUnit report could not be written. See the log." ;;
2) result="error" meaning="Invalid input, or no test in the project has this slug. Check the slug, and that its file is pushed (auretis push)." ;;
3) result="failed" meaning="The tests did not pass: a test case failed, or the run was cancelled or skipped." ;;
4) result="error" meaning="Token problem: missing, invalid, revoked, for another project, or without permission. Check the token secret." ;;
5) result="error" meaning="auretis.config.yaml is invalid. See the log for the problems." ;;
6) result="refused" meaning="The server did not start the run: a run of these tests is in progress, the token is rate limited, or the tests cannot start." ;;
124) result="still running" meaning="Stopped waiting at the timeout. The run goes on: follow the link." ;;
130 | 143) result="interrupted" meaning="Interrupted: the run's cancellation was requested. See the log for whether it was confirmed." ;;
*) result="error" meaning="auretis exited with code $code. See the log." ;;
esac

# The slug goes into Markdown only when it is a valid slug.
label="Auretis run"
if [[ "$slug" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
  label="Auretis run \`$slug\`"
fi
summary "### $label: $result" "" "$meaning (exit code $code)" ""
if [ -n "$url" ]; then
  summary "[Open the run]($url)" ""
fi

# The verdict block: from the PASSED or FAILED line to the end, or the last
# lines of the log when there is no verdict. It goes in a fence longer than
# any run of backticks in it, so test names cannot end the block early.
verdict="$(awk '/^(PASSED|FAILED) /{found=1} found' "$log")"
if [ -z "$verdict" ]; then
  verdict="$(tail -n 20 "$log")"
fi
if [ -n "$verdict" ]; then
  longest="$(printf '%s\n' "$verdict" | grep -oE '`+' | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')"
  width=3
  if [ "$longest" -ge 3 ]; then
    width=$((longest + 1))
  fi
  fence="$(printf '%*s' "$width" '' | tr ' ' '`')"
  summary "$fence" "$verdict" "$fence"
fi

rm -rf "$tmp"
exit "$code"
