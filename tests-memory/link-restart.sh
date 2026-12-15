#!/usr/bin/env bash
#
# A store that holds a link reopens in a fresh process (#110).  Three
# SBCL images, one after another, on one scratch store:
#   1. a store is written with no relation a link;
#   2. it is opened, read and written, and a link is declared at run
#      time and written;
#   3. a fresh process opens it again, reads the link and writes one.
#
#   LINK_RESTART_REGISTRY=<this checkout>:<engine>[:...] \
#     tests-memory/link-restart.sh
#
# With OLD_CL_LLM naming a checkout of this library from before #110,
# image 1 runs that code, so the store is one a deployed program
# holds: its family in the old form.  Exits 0 when every check passed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
: "${LINK_RESTART_REGISTRY:?name the engine checkout (see the header)}"
DIR="$(mktemp -d "${TMPDIR:-/tmp}/cl-llm-link-restart-XXXXXX")"
export LINK_RESTART_DIR="$DIR/"
export XDG_CACHE_HOME="${LINK_RESTART_CACHE:-$DIR/cache}"
NEW="$ROOT:$LINK_RESTART_REGISTRY"
OLD="${OLD_CL_LLM:+$OLD_CL_LLM:$LINK_RESTART_REGISTRY}"
status=0
run () {
  LINK_RESTART_REGISTRY="$1" sbcl --dynamic-space-size 4096 \
    --non-interactive --load "$HERE/two-images/$2" > "$DIR/out" 2>&1 \
    || status=1
  grep -E "^(ok  |FAIL|link-restart image)" "$DIR/out" \
    || { status=1; tail -5 "$DIR/out"; }
}
echo "== 1. a store from before${OLD_CL_LLM:+ (the old library)}"
run "${OLD:-$NEW}" before.lisp
echo "== 2. opened, and a link written"
run "$NEW" first.lisp
echo "== 3. a fresh process"
run "$NEW" second.lisp
find "$DIR" -depth -delete 2>/dev/null
[ "$status" -eq 0 ] && echo "link-restart: PASS" || echo "link-restart: FAIL"
exit "$status"
