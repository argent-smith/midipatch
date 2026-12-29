#!/usr/bin/env bash
set -euo pipefail
export MIDIPATCH_LANG=en
opam exec -- dune build experiments/runloop/probe.exe bin/main.exe
probe=_build/default/experiments/runloop/probe.exe
cli=_build/default/bin/main.exe
bounded() { perl -e 'alarm 45; exec @ARGV or die $!' "$@"; }
bounded "$cli" devices >/dev/null || { echo "CoreMIDI unavailable" >&2; exit 1; }
run_probe() {
  local output rc
  if output=$(bounded "$probe" "$@" 2>&1); then
    printf '%s\n' "$output"
    return
  else
    rc=$?
  fi
  printf '%s\n' "$output" >&2
  if [[ "$output" != *'Failure("midipatch run-loop observer (-304)")'* ]]; then
    return "$rc"
  fi
  echo "CoreMIDI client unavailable (-304), retrying once" >&2
  sleep 2
  bounded "$probe" "$@"
}
run_probe --cycles 2
run_probe --burst
run_probe --cancel
run_probe --poll --cycles 2
tmp=$(mktemp -d)
export MP_TEST_LOG="$tmp/router.log"
cleanup() {
  for pid in "${router:-}" "${fixture:-}"; do
    if [[ -n "$pid" ]]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" || true
    fi
  done
  cat "$MP_TEST_LOG"
  local prefix ports
  prefix=$(grep -Eo "MP-CI-[0-9]+" "$tmp/plan" | head -1 || true)
  rm -rf "$tmp"
  if [[ -n "$prefix" ]]; then
    ports=$(bounded "$cli" devices) || exit 1
    if [[ "$ports" == *"$prefix"* ]]; then echo "Leaked fixture $prefix" >&2; exit 1; fi
  fi
}
trap cleanup EXIT
: > "$MP_TEST_LOG"
perl -e 'alarm 45; exec @ARGV or die $!' "$probe" --delivery > "$tmp/plan" &
fixture=$!
until grep -q '}$' "$tmp/plan"; do kill -0 "$fixture"; sleep 0.1; done
perl -e 'alarm 55; exec @ARGV or die $!' "$cli" start --plain --runloop -c "$tmp/plan" > "$MP_TEST_LOG" 2>&1 &
router=$!
wait "$fixture"
fixture=
kill "$router"
wait "$router"
router=
