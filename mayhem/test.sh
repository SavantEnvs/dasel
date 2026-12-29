#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# RUN the oracle binary mayhem/build.sh produced: the real dasel CLI, normal flags, dynamically linked
# (so the gate's LD_PRELOAD neuter can reach it). Known input -> exact expected output.
DASEL="$SRC/mayhem-build/dasel-cli"
[ -x "$DASEL" ] || { echo "test.sh: $DASEL missing (build.sh bug)" >&2; emit_ctrf dasel-kat 0 1 0; exit 1; }

pass=0; fail=0
# kat <name> <expected stdout> <stdin> <dasel args...>
kat() {
  local name="$1" want="$2" input="$3"; shift 3
  local got
  got=$(printf '%s' "$input" | "$DASEL" "$@" 2>&1)
  if [ "$got" == "$want" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want [$want] got [$got]" >&2; fi
}

J='{"name":"Tom","age":30,"tags":["a","b","c"],"users":[{"n":"A","age":25},{"n":"B","age":17}]}'
kat select-string   '"Tom"'  "$J" -i json -o json 'name'
kat select-number   '30'     "$J" -i json -o json 'age'
kat index           '"c"'    "$J" -i json -o json 'tags[2]'
kat arith           '35'     "$J" -i json -o json 'age + 5'
kat len             '3'      "$J" -i json -o json 'len(tags)'
kat filter-map      '"A"'    "$J" -i json -o json 'users.filter(age > 18).map(n)[0]'
kat json-to-yaml    "$(printf 'a: 1\nb:\n    - x\n    - y')" '{"a":1,"b":["x","y"]}' -i json -o yaml
kat yaml-to-json    "$(printf '{\n    "k": "v",\n    "n": 2\n}')" $'k: v\nn: 2\n' -i yaml -o json
kat toml-to-json    "$(printf '{\n    "t": {\n        "x": 1\n    }\n}')" $'[t]\nx = 1\n' -i toml -o json
kat json-to-toml    'b = [1, 2, 3]' '{"a":{"b":[1,2,3]}}' -i json -o toml 'a'
kat csv-select      '"Bob"'  $'id,name\n1,Alice\n2,Bob\n' -i csv -o json '$this[1].name'
# a malformed selector must be rejected: non-zero exit
if printf '{"a":1}' | "$DASEL" -i json -o json 'a.b.nope(' >/dev/null 2>&1; then fail=$((fail+1)); echo "FAIL bad selector accepted" >&2; else pass=$((pass+1)); fi

emit_ctrf dasel-kat "$pass" "$fail" 0
