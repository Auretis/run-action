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

log="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/auretis-run-$$.log"
# stdout and stderr go through one pipe so the log keeps their order; the
# CLI writes plain text in CI (progress on stderr, the verdict on stdout).
auretis "${args[@]}" 2>&1 | tee "$log"
code=${PIPESTATUS[0]}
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
1) result="error" meaning="The command failed: network, server, interrupted, or the JUnit report could not be written. See the log." ;;
2) result="error" meaning="Invalid input, or no test in the project has this slug. Check the slug, and that its file is pushed (auretis push)." ;;
3) result="failed" meaning="The tests did not pass: a test case failed, or the run was cancelled or skipped." ;;
4) result="error" meaning="Token problem: missing, invalid, revoked, for another project, or without permission. Check the token secret." ;;
5) result="error" meaning="auretis.config.yaml is invalid. See the log for the problems." ;;
6) result="refused" meaning="The server did not start the run: a run of these tests is in progress, the token is rate limited, or the tests cannot start." ;;
124) result="still running" meaning="Stopped waiting at the timeout. The run goes on: follow the link." ;;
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

rm -f "$log"
exit "$code"
