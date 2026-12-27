#!/usr/bin/env bash
# Checks how scripts/run.sh handles a cancelled job on Linux and macOS, with
# a stub auretis on PATH instead of the CLI. The runner signals only the
# step's own process (SIGINT, then SIGTERM), and action.yml execs run.sh as
# that process, so each case signals run.sh's PID alone and checks that:
#
# - the stub received the signal (run.sh forwarded it),
# - the stub's last line reached the log and the step summary,
# - run.sh exited with the stub's exit code, with exit-code and run-url set:
#   128 plus the signal's number when the stub ends by the signal, as the CLI
#   does, and 1 when it exits 1, as older CLI versions do.
#
# A plain run with no signal checks that the exit code and outputs still
# come through. Needs bash and python3.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# The stub prints the CLI's "Started" line, then waits. On SIGINT or SIGTERM
# it prints a cancel line and ends by that signal, as the CLI does. With
# STUB_EXIT_1 set it exits 1 instead, as older CLI versions do. With
# STUB_QUICK set it ends at once, so run.sh may reap it while its trap runs. It is
# Python because a background job starts with SIGINT ignored and bash cannot
# trap a signal it started with ignored; Python's handler, like Go's
# signal.Notify, replaces the ignore.
cat >"$work/bin/auretis" <<'EOF'
#!/usr/bin/env python3
import os
import signal
import sys
import time

def cancel(signum, frame):
    if not os.environ.get("STUB_QUICK"):
        print(f"Interrupted ({signal.Signals(signum).name}): cancel requested", flush=True)
    if os.environ.get("STUB_EXIT_1"):
        os._exit(1)
    signal.signal(signum, signal.SIG_DFL)
    os.kill(os.getpid(), signum)

signal.signal(signal.SIGINT, cancel)
signal.signal(signal.SIGTERM, cancel)
print('Started suite "Checkout" (checkout): https://app.example.com/projects/p/runs/r1', file=sys.stderr, flush=True)
open(os.environ["STUB_READY"], "w").close()
if os.environ.get("STUB_EXIT"):
    print("FAILED checkout", flush=True)
    sys.exit(int(os.environ["STUB_EXIT"]))
time.sleep(60)
print("the stub was never signalled", flush=True)
sys.exit(42)
EOF
chmod +x "$work/bin/auretis"

fail=0
error() {
  echo "FAIL: $1: $2"
  fail=$((fail + 1))
}

# run_case NAME SIGNAL WANT_CODE WANT_LINE: runs run.sh, sends SIGNAL to its
# PID once the stub is ready (none when SIGNAL is empty), and checks the
# result.
run_case() {
  local name="$1" sig="$2" want_code="$3" want_line="$4"
  local dir="$work/$name" before="$fail"
  mkdir -p "$dir/temp"
  : >"$dir/output"
  : >"$dir/summary"
  # A shell script's background job starts with SIGINT ignored, and bash
  # keeps a signal ignored at startup ignored even when it sets a trap. The
  # runner starts the step with SIGINT at its default, so the wrapper
  # restores the default before it execs run.sh (same PID).
  PATH="$work/bin:$PATH" \
    STUB_READY="$dir/ready" \
    GITHUB_OUTPUT="$dir/output" \
    GITHUB_STEP_SUMMARY="$dir/summary" \
    RUNNER_TEMP="$dir/temp" \
    INPUT_SLUG=checkout \
    python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
    bash "$root/scripts/run.sh" >"$dir/stdout" 2>&1 &
  local pid=$!

  local i
  for ((i = 0; i < 100; i++)); do
    [ -e "$dir/ready" ] && break
    sleep 0.1
  done
  if [ ! -e "$dir/ready" ]; then
    error "$name" "the stub never started"
  fi
  if [ -n "$sig" ]; then
    kill -s "$sig" "$pid"
  fi

  # The stub sleeps 60s, so run.sh still running after 15s means the signal
  # never reached it.
  for ((i = 0; i < 150; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then
    error "$name" "run.sh still running 15s after SIG$sig"
    pkill -P "$pid" 2>/dev/null
    kill -s KILL "$pid" 2>/dev/null
  fi
  wait "$pid"
  local code=$?

  [ "$code" = "$want_code" ] || error "$name" "run.sh exited $code, want $want_code"
  grep -qxF "exit-code=$want_code" "$dir/output" || error "$name" "no exit-code=$want_code output: $(cat "$dir/output")"
  grep -qxF "run-url=https://app.example.com/projects/p/runs/r1" "$dir/output" || error "$name" "no run-url output: $(cat "$dir/output")"
  grep -qF "$want_line" "$dir/stdout" || error "$name" "the log lacks \"$want_line\": $(cat "$dir/stdout")"
  grep -qF "$want_line" "$dir/summary" || error "$name" "the summary lacks \"$want_line\": $(cat "$dir/summary")"
  if [ -n "$(ls -A "$dir/temp")" ]; then
    error "$name" "run.sh left files in RUNNER_TEMP: $(ls -A "$dir/temp")"
  fi
  [ "$fail" != "$before" ] || echo "ok: $name"
}

run_case sigint INT 130 "Interrupted (SIGINT): cancel requested"
run_case sigterm TERM 143 "Interrupted (SIGTERM): cancel requested"
STUB_EXIT_1=1 run_case sigint-exit-1 INT 1 "Interrupted (SIGINT): cancel requested"
STUB_EXIT_1=1 run_case sigterm-exit-1 TERM 1 "Interrupted (SIGTERM): cancel requested"
# The stub's "Started" line is the only line it prints in this case.
for i in 1 2 3 4 5; do
  STUB_QUICK=1 run_case "sigterm-quick-$i" TERM 143 "Started suite"
  STUB_QUICK=1 run_case "sigint-quick-$i" INT 130 "Started suite"
done
STUB_EXIT=3 run_case plain "" 3 "FAILED checkout"

[ "$fail" = 0 ]
