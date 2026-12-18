#!/usr/bin/env bash
# Coverage of the offline suites: which code no test runs (#102).
# Each group of suites in a fresh image under SBCL's sb-cover,
# through asdf:test-system as CI runs them:
#   ci      the ten suites test.yml runs, in its order
#   eval    cl-llm/eval and cl-llm/rag/eval
#   vivace  cl-llm/rag/vivace, alone: its heap tests need the small
#           buffer pool to be the first graph's
#
#   CL_LLM_ASDF_REGISTRY=<engine>:<cl-temporal-extent>:<cl-mcp>:<opsis> \
#     tests/coverage.sh [ci|eval|vivace]...          (default: all)
#
# The registry names the dependency trees, as in CI (docs/ci.md); this
# checkout goes first, and Quicklisp's local-projects is switched off.
# Reports go to $COVER_DIR (default ${TMPDIR:-/tmp}/cl-llm-coverage),
# one directory a group, with cover-index.html at its top.
# tests/coverage-report.py reads them: `summary DIR`, and `changed DIR
# BASE` for the lines a branch changed.
#
# Only this repository's systems are instrumented, compiled in every
# run into a FASL cache of their own ($COVER_CACHE, default
# ~/.cache/cl-llm-coverage), so an ordinary build never loads them.
# One coverage run of a checkout at a time.
#
# Exits 1 when a suite failed (its report is still written) or a group
# wrote no report, 2 on a usage or setup error.
set -u
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$_here" || exit 2
if [ -z "${CL_LLM_ASDF_REGISTRY:-}" ]; then
  echo "coverage.sh: set CL_LLM_ASDF_REGISTRY to the engine," \
       "cl-temporal-extent, cl-mcp and opsis trees (docs/ci.md)" >&2
  exit 2
fi
export CL_LLM_ASDF_REGISTRY="$_here:$CL_LLM_ASDF_REGISTRY"
export XDG_CACHE_HOME="${COVER_CACHE:-$HOME/.cache/cl-llm-coverage}"
OUT="${COVER_DIR:-${TMPDIR:-/tmp}/cl-llm-coverage}"
[ $# -eq 0 ] && set -- ci eval vivace
for group in "$@"; do
  case "$group" in
    ci|eval|vivace) ;;
    *) echo "usage: tests/coverage.sh [ci|eval|vivace]..." >&2
       exit 2 ;;
  esac
done

status=0
for group in "$@"; do
  dir="$OUT/$group"
  rm -rf "$dir"
  echo "=== $group -> $dir"
  COVER_GROUP="$group" COVER_OUT="$dir/" \
    sbcl --dynamic-space-size 8192 --non-interactive \
      --load "$_here/tests/coverage.lisp" || status=1
  [ -f "$dir/cover-index.html" ] || { echo "no report for $group" >&2
                                      status=1; }
done
python3 "$_here/tests/coverage-report.py" summary "$OUT"
exit $status
