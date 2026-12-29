#!/usr/bin/env bash
#
# mayhem/build.sh — build dasel's libFuzzer harnesses (go-118-fuzz-build + clang/ASan link) and
# the normal-flags CLI used by mayhem/test.sh. Runs as `mayhem` in /mayhem.
#
# AIR-GAPPED (SPEC §6.5): the module cache under $GOMODCACHE (pinned by the Dockerfile ENV) doubles
# as a file proxy, listed first in GOPROXY, so the offline PATCH re-run resolves from it. The first,
# online build fills it. Idempotent: harness packages are regenerated each run.
set -euo pipefail

[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
# ASan-only for the Go libFuzzer link (the Go code is memory safe; UBSan has nothing to see).
: "${SANITIZER_FLAGS=-fsanitize=address}"
: "${MAYHEM_JOBS:=$(nproc)}"
export CC CXX LIB_FUZZING_ENGINE SANITIZER_FLAGS MAYHEM_JOBS
# DWARF < 4 (SPEC §6.2 item 10): the clang shim objects are the first CU of every binary.
: "${GO_DEBUG_FLAGS:=-g -gdwarf-3}"

export GOFLAGS="${GOFLAGS:--mod=mod}"
export GOPROXY="${GOPROXY:-file://$(go env GOMODCACHE)/cache/download,https://proxy.golang.org,direct}"

cd "$SRC"
go version

# ── the oracle binary: the real CLI, NORMAL flags, linked dynamically ────────────────────────
# test.sh asserts its output; a statically linked Go binary would be immune to the gate's
# LD_PRELOAD neuter, so force external linking against libc (cgo) and verify it.
mkdir -p "$SRC/mayhem-build"
CGO_ENABLED=1 go build -ldflags='-linkmode=external' -o "$SRC/mayhem-build/dasel-cli" ./cmd/dasel
file "$SRC/mayhem-build/dasel-cli" | grep 'dynamically linked' >/dev/null \
  || { echo "build.sh: dasel-cli is not dynamically linked; the test oracle would not survive the sabotage check" >&2; exit 1; }

# ── the fuzz harnesses ───────────────────────────────────────────────────────────────────────
# go-118-fuzz-build wants its testing shim on the module graph (tidy first, then get).
go mod tidy
go get github.com/AdamKorcz/go-118-fuzz-build/testing

SHIM_O="$SRC/mayhem-build/go_runtime_ready.o"
$CC $GO_DEBUG_FLAGS -c "$SRC/mayhem/go_runtime_ready.c" -o "$SHIM_O"
LSAN_O="$SRC/mayhem-build/lsan_off.o"
$CXX $SANITIZER_FLAGS $GO_DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$LSAN_O"

H="$SRC/mayhem/harnesses"
STAGE="$SRC/_mayhem_harness"   # `_` prefix: invisible to `go build ./...` / `go test ./...`
rm -rf "$STAGE"

# target name -> harness template [format]
TARGETS="selector_parse:selector_parse: execute_selector:execute_selector: selector_doc:selector_doc: convert:convert:"
for f in json yaml toml xml csv ini hcl kdl dasel; do TARGETS="$TARGETS reader_$f:reader:$f"; done

for spec in $TARGETS; do
  IFS=: read -r name tmpl fmt <<<"$spec"
  mkdir -p "$STAGE/$name"
  sed "s/@FORMAT@/$fmt/g" "$H/$tmpl.go.src" > "$STAGE/$name/harness.go"
  echo "=== building $name ==="
  go-118-fuzz-build -func FuzzTarget -o "$SRC/mayhem-build/$name.a" "./_mayhem_harness/$name"
  $CXX $SANITIZER_FLAGS $LIB_FUZZING_ENGINE $GO_DEBUG_FLAGS "$SHIM_O" "$LSAN_O" \
      "$SRC/mayhem-build/$name.a" -o "/mayhem/$name"
  # No `grep -q`: under pipefail nm would die of SIGPIPE.
  nm "/mayhem/$name" | grep ' T LLVMFuzzerInitialize$' >/dev/null \
    || { echo "build.sh: init-ordering shim missing from /mayhem/$name" >&2; exit 1; }
done
echo "build.sh complete"
