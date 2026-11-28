#!/usr/bin/env bash
# ============================================================================
# verify-tree.sh -- strict source-tree verification for the ARMSX2 Diag build.
#
# Compares the tree checked out by GitHub Actions (pinned commit + diagnostic patch) with the
# AUDITED manifest, and classifies every difference. The audited manifest and fingerprint are
# NEVER edited; the only thing that can be set aside is a narrow, evidence-checked class of
# "extra" files that exist in the pinned commit but were absent from the audited ZIP.
#
# Usage:
#   verify-tree.sh <tree_dir> <audited_manifest.gz> <fingerprint_file> <report_file> [expected_extras_file]
#
# Rules (all must hold, otherwise the script exits 1 after writing a COMPLETE report):
#   R1  No audited file may be MODIFIED (content differs) or REMOVED (missing).
#   R2  Every file in the tree that is NOT in the audited manifest is an "extra". Each extra must:
#         a) live under libjpeg-turbo/ or libwebp/ (the only directories where it was observed),
#         b) be tracked by git at the pinned commit and be clean (git is the authority on content),
#         c) NOT be a file type that can change what gets compiled (sources, headers, assembly,
#            CMake/Make/Gradle files, templates, scripts).
#   R3  The number of extras must equal EXPECTED_EXTRA_COUNT (12, as observed on the first run),
#       or, if expected_extras_file is given, the extras must match that list EXACTLY.
#   R4  After setting the extras aside, the fingerprint of everything else must equal the audited
#       fingerprint, unchanged.
# ============================================================================
set -euo pipefail

TREE="${1:?usage: $0 <tree_dir> <audited_manifest.gz> <fingerprint_file> <report_file> [expected_extras_file]}"
MANIFEST_GZ="${2:?missing audited manifest}"
FP_FILE="${3:?missing fingerprint file}"
REPORT="${4:?missing report path}"
EXTRAS_FILE="${5:-}"

PREFIX_1="./platforms/android/app/src/main/cpp/3rdparty/libjpeg-turbo/"
PREFIX_2="./platforms/android/app/src/main/cpp/3rdparty/libwebp/"
EXPECTED_EXTRA_COUNT="${EXPECTED_EXTRA_COUNT:-12}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$REPORT")"
: > "$REPORT"
log() { printf '%s\n' "$*" | tee -a "$REPORT"; }
PROBLEMS=()
problem() { PROBLEMS+=("$*"); }

# ---- manifests -------------------------------------------------------------------------------
( cd "$TREE" && find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum ) \
  > "$WORK/actual.manifest"
zcat "$MANIFEST_GZ" > "$WORK/audited.manifest"
WANT_FP="$(head -1 "$FP_FILE" | cut -d' ' -f1)"

if grep -q '^\\' "$WORK/actual.manifest" "$WORK/audited.manifest"; then
  problem "a manifest contains escaped file names (backslash); this script does not support them"
fi

# ---- classify: added / modified / removed -----------------------------------------------------
: > "$WORK/added.txt"; : > "$WORK/modified.txt"; : > "$WORK/removed.txt"
awk -v d="$WORK" '
  function p(l) { return substr(l, 67) }          # 64 hex chars + 2 spaces, then the path
  FILENAME == ARGV[1] { a[p($0)] = substr($0, 1, 64); next }
  { path = p($0); h = substr($0, 1, 64); seen[path] = 1
    if (!(path in a))      print path > (d "/added.txt")
    else if (a[path] != h) print path > (d "/modified.txt") }
  END { for (path in a) if (!(path in seen)) print path > (d "/removed.txt") }
' "$WORK/audited.manifest" "$WORK/actual.manifest"
for f in added modified removed; do LC_ALL=C sort -o "$WORK/$f.txt" "$WORK/$f.txt"; done

N_AUD="$(wc -l < "$WORK/audited.manifest")"; N_ACT="$(wc -l < "$WORK/actual.manifest")"
N_ADD="$(wc -l < "$WORK/added.txt")"; N_MOD="$(wc -l < "$WORK/modified.txt")"; N_REM="$(wc -l < "$WORK/removed.txt")"

log "== source tree verification =="
log "audited files : $N_AUD"
log "actual files  : $N_ACT"
log "added (extra) : $N_ADD"
log "modified      : $N_MOD"
log "removed       : $N_REM"

# R1 -------------------------------------------------------------------------------------------
if [ "$N_MOD" -gt 0 ]; then
  problem "R1: $N_MOD audited file(s) have DIFFERENT content"
  log ""; log "-- MODIFIED (complete list) --"; while IFS= read -r p; do log "  $p"; done < "$WORK/modified.txt"
fi
if [ "$N_REM" -gt 0 ]; then
  problem "R1: $N_REM audited file(s) are MISSING"
  log ""; log "-- REMOVED (complete list) --"; while IFS= read -r p; do log "  $p"; done < "$WORK/removed.txt"
fi

# R2 -------------------------------------------------------------------------------------------
is_build_affecting() { # basename -> 0 when the file type can change what is compiled
  local b; b="$(basename "$1" | tr '[:upper:]' '[:lower:]')"
  case "$b" in
    *.c|*.cc|*.cpp|*.cxx|*.c++|*.h|*.hh|*.hpp|*.hxx|*.inc|*.inl|*.s|*.asm|*.nasm|*.asmh) return 0 ;;
    cmakelists.txt|*.cmake|makefile*|*.mk|*.am|*.in|*.gradle|*.kts|*.java|*.kt) return 0 ;;
    *.py|*.sh|*.def|*.ld|*.rc|*.m|*.mm|*.swift) return 0 ;;
  esac
  return 1
}

if [ "$N_ADD" -gt 0 ]; then
  log ""; log "-- EXTRA files not in the audited manifest (complete list) --"
  log "   columns: path | git mode | git blob | bytes | verdict"
  while IFS= read -r p; do
    rel="${p#./}"
    verdict="ok"
    case "$p" in "$PREFIX_1"*|"$PREFIX_2"*) : ;; *) verdict="OUTSIDE-ALLOWED-DIRS"; problem "R2a: extra outside libjpeg-turbo/libwebp: $p" ;; esac
    if git -C "$TREE" ls-files --error-unmatch -- ":(literal)$rel" >/dev/null 2>&1; then
      if [ -n "$(git -C "$TREE" status --porcelain -- ":(literal)$rel")" ]; then
        verdict="TRACKED-BUT-MODIFIED"; problem "R2b: extra is modified relative to the commit: $p"
      fi
      info="$(git -C "$TREE" ls-files -s -- ":(literal)$rel" | awk '{print $1 " " $2}')"
    else
      verdict="NOT-TRACKED-BY-GIT"; problem "R2b: extra is not tracked by git at the pinned commit: $p"
      info="- -"
    fi
    if is_build_affecting "$p"; then
      verdict="BUILD-AFFECTING-TYPE"; problem "R2c: extra is a source/build file type and needs review: $p"
    fi
    log "  $p | $info | $(stat -c%s "$TREE/$rel" 2>/dev/null || echo '?') | $verdict"
  done < "$WORK/added.txt"
fi

# R3 -------------------------------------------------------------------------------------------
if [ -n "$EXTRAS_FILE" ] && [ -f "$EXTRAS_FILE" ]; then
  sed -e 's#^\./##' -e 's#^#./#' -e '/^\.\/$/d' "$EXTRAS_FILE" | LC_ALL=C sort > "$WORK/expected_extras.txt"
  if ! cmp -s "$WORK/expected_extras.txt" "$WORK/added.txt"; then
    problem "R3: extras differ from the pinned list $EXTRAS_FILE"
    log ""; log "-- diff (expected list vs actual extras) --"
    diff "$WORK/expected_extras.txt" "$WORK/added.txt" | while IFS= read -r l; do log "  $l"; done || true
  else
    log ""; log "R3: extras match the pinned list $EXTRAS_FILE exactly"
  fi
else
  if [ "$N_ADD" -ne "$EXPECTED_EXTRA_COUNT" ]; then
    problem "R3: expected exactly $EXPECTED_EXTRA_COUNT extra file(s), found $N_ADD"
  fi
fi

# R4 -------------------------------------------------------------------------------------------
awk 'FILENAME == ARGV[1] { skip[$0] = 1; next } { if (!(substr($0, 67) in skip)) print }' \
  "$WORK/added.txt" "$WORK/actual.manifest" > "$WORK/relevant.manifest"
GOT_FP="$(sha256sum "$WORK/relevant.manifest" | cut -d' ' -f1)"
log ""
log "fingerprint of the tree without the extras : $GOT_FP"
log "audited fingerprint (unchanged)            : $WANT_FP"
if [ "$GOT_FP" != "$WANT_FP" ]; then
  problem "R4: fingerprint of the relevant files does not match the audited fingerprint"
fi

# ---- verdict ------------------------------------------------------------------------------------
log ""
if [ "${#PROBLEMS[@]}" -gt 0 ]; then
  log "RESULT: FAILED (${#PROBLEMS[@]} problem(s))"
  for pr in "${PROBLEMS[@]}"; do log "  - $pr"; done
  exit 1
fi
log "RESULT: PASSED. Every audited file is byte-identical; the $N_ADD extra file(s) above are committed,"
log "        clean, non-build file types, set aside only because the audited ZIP did not contain them."
