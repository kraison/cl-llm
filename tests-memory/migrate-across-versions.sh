#!/usr/bin/env bash
#
# A store written before #111 opens and migrates in this library (#112).
# Two SBCL images on one scratch store:
#   1. the library before #111 and the engine of its day write the
#      store: the banners fixture captured with BN-NOTE and BN-LINK
#      entries, endpoint vectors with no VECTOR-OF edge, and a belief
#      of a relation the next image declares a link;
#   2. this library and a current engine open it, refuse a plain open,
#      migrate it with the banner step and then the vector step, and
#      read what image one wrote.
#
#   MIGRATE_REGISTRY="<new engine>:<deps>" \
#   [MIGRATE_ENGINE_GIT=<a vivace-graph clone>] \
#     tests-memory/migrate-across-versions.sh
#
# MIGRATE_ENGINE_GIT defaults to the registry's first entry; the old
# engine is archived from that clone.  Exits 0 when every check passed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
: "${MIGRATE_REGISTRY:?name the engine checkout (see the header)}"
OLD_ENGINE=c2a61ca2a076895e77d047f5032a44af65040ce1
OLD_CL_LLM=4d5c4c3d8db054cf0f14ddf325cddea93457ea41
ENGINE_GIT="${MIGRATE_ENGINE_GIT:-${MIGRATE_REGISTRY%%:*}}"
DIR="$(mktemp -d "${TMPDIR:-/tmp}/cl-llm-migrate-across-XXXXXX")"
cleanup () { find "${DIR:?}" -depth -delete 2>/dev/null; }
trap cleanup EXIT
export XDG_CACHE_HOME="${MIGRATE_CACHE:-$DIR/cache}"
export MIGRATE_DIR="$DIR/"
export MIGRATE_STORE="$DIR/store/"
export MIGRATE_SYS="$DIR/sys/"
export MIGRATE_FIXTURE="$ROOT/tests-memory/fixtures/banners/"
case "$MIGRATE_REGISTRY" in
  *:*) DEPS=":${MIGRATE_REGISTRY#*:}" ;;
  *)   DEPS="" ;;
esac
OLD_REG="$DIR/old/cl-llm:$DIR/old/engine$DEPS"
NEW_REG="$ROOT:$MIGRATE_REGISTRY"
status=0
mkdir -p "$DIR/old/cl-llm" "$DIR/old/engine"
git -C "$ENGINE_GIT" archive --format=tar \
    --output="$DIR/old-engine.tar" "$OLD_ENGINE" \
  && tar -xf "$DIR/old-engine.tar" -C "$DIR/old/engine" \
  || { echo "migrate-across-versions: cannot archive the old engine" >&2
       exit 1; }
git -C "$ROOT" archive --format=tar \
    --output="$DIR/old-cl-llm.tar" "$OLD_CL_LLM" \
  && tar -xf "$DIR/old-cl-llm.tar" -C "$DIR/old/cl-llm" \
  || { echo "migrate-across-versions: cannot archive the old library" >&2
       exit 1; }
run () {
  MIGRATE_REGISTRY="$1" MIGRATE_EXPECT_CL_LLM="$2" \
    MIGRATE_EXPECT_GRAPH_DB="$3" \
    sbcl --dynamic-space-size 4096 --non-interactive \
      --load "$HERE/migrate/$4" > "$DIR/out" 2>&1 || status=1
  grep -E "^(ok  |FAIL|migrate image)" "$DIR/out" \
    || { status=1; tail -5 "$DIR/out"; }
}
echo "== 1. the store as the library before #111 wrote it"
run "$OLD_REG" "$DIR/old/cl-llm" "$DIR/old/engine" old.lisp
echo "== 2. this library and the engine migrate it"
run "$NEW_REG" "$ROOT" "${MIGRATE_REGISTRY%%:*}" new.lisp
[ "$status" -eq 0 ] && echo "migrate-across-versions: PASS" \
  || echo "migrate-across-versions: FAIL"
exit "$status"
