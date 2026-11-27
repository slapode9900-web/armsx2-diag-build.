#!/usr/bin/env bash
# ============================================================================
# verify-diag-apk.sh -- checks a diagnostic APK produced by build-diag-apk.sh.
# Read-only: it inspects the APK and never installs it.
#
# Usage:  ORIG_APK=/path/original.apk ./verify-diag-apk.sh /path/diag.apk
# STATUS: written without the ability to run it against a real build; first run is its first test.
# ============================================================================
set -uo pipefail

APK="${1:?usage: $0 <diag.apk>}"
EXPECT_ID="${APK_ID:-com.armsx2.diag}"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
[[ -f "$APK" ]] || { echo "FATAL: $APK not found"; exit 1; }
[[ -n "$SDK" && -d "$SDK/build-tools" ]] || { echo "FATAL: ANDROID_HOME/build-tools not found"; exit 1; }
BT="$(find "$SDK/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)"
AAPT2="$BT/aapt2"; APKSIGNER="$BT/apksigner"
for t in "$AAPT2" "$APKSIGNER"; do [[ -x "$t" ]] || { echo "FATAL: missing $t"; exit 1; }; done

FAIL=0
check() { # description, command...
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $d"; else echo "FAIL  $d"; FAIL=1; fi
}

echo "== APK =="; echo "path   : $APK"
echo "size   : $(stat -c%s "$APK" 2>/dev/null || stat -f%z "$APK") bytes"
echo "sha256 : $(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1 || shasum -a 256 "$APK" | cut -d' ' -f1)"

echo; echo "== manifest (aapt2 badging) =="
BADGING="$("$AAPT2" dump badging "$APK" 2>&1)"
echo "$BADGING" | grep -E "^package:|^sdkVersion|^targetSdkVersion|^native-code|^application-label:" | cut -c1-200
check "package is $EXPECT_ID (side-by-side, does not replace com.armsx2)" grep -q "package: name='$EXPECT_ID'" <<<"$BADGING"
check "native-code is arm64-v8a only" bash -c "grep -q \"^native-code: 'arm64-v8a'\$\" <<<\"\$1\"" _ "$BADGING"
check "minSdkVersion is 30" grep -q "^sdkVersion:'30'" <<<"$BADGING"

echo; echo "== signature =="
"$APKSIGNER" verify --verbose --print-certs "$APK" 2>&1 | grep -E "Verifies|Verified using|Signer #1 certificate (DN|SHA-256)" | cut -c1-160
check "apksigner verify" "$APKSIGNER" verify "$APK"

echo; echo "== native libraries =="
unzip -l "$APK" 'lib/*' | awk '$4 ~ /\.so$/ {printf "%-12s %s\n",$1,$4}'
check "no non-arm64 ABI directories" bash -c "! unzip -l \"\$1\" 'lib/*' | grep -E 'lib/(armeabi|x86)' " _ "$APK"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
unzip -q -o "$APK" 'lib/arm64-v8a/*' -d "$TMP" 2>/dev/null
if command -v readelf >/dev/null 2>&1 && [[ -f "$TMP/lib/arm64-v8a/libemucore.so" ]]; then
  echo; echo "== libemucore.so =="
  readelf -h "$TMP/lib/arm64-v8a/libemucore.so" | awk '/Machine:/{print "machine: "$2" "$3}'
  echo "LOAD alignment: $(readelf -lW "$TMP/lib/arm64-v8a/libemucore.so" | awk '/LOAD/{print $NF}' | sort -u | tr '\n' ' ')"
  echo "sha256: $(sha256sum "$TMP/lib/arm64-v8a/libemucore.so" | cut -d' ' -f1)"
fi

echo; echo "== diagnostic present in the dex (survives R8: string literal) =="
check "diagnostic report header string found in classes*.dex" bash -c "unzip -p \"\$1\" 'classes*.dex' | grep -a -q 'ARMSX2 CPU topology diagnostic (report format v'" _ "$APK"

if [[ -n "${ORIG_APK:-}" && -f "$ORIG_APK" ]]; then
  echo; echo "== comparison with the original APK =="
  OT="$(mktemp -d)"; unzip -q -o "$ORIG_APK" 'lib/arm64-v8a/*' -d "$OT" 2>/dev/null
  echo "-- native libs only in original (expected: Discord / librashader if their inputs were absent):"
  comm -23 <(cd "$OT/lib/arm64-v8a" && ls | sort) <(cd "$TMP/lib/arm64-v8a" && ls | sort) | sed 's/^/   /'
  echo "-- native libs only in the diagnostic build:"
  comm -13 <(cd "$OT/lib/arm64-v8a" && ls | sort) <(cd "$TMP/lib/arm64-v8a" && ls | sort) | sed 's/^/   /'
  if command -v nm >/dev/null 2>&1; then
    comm -3 <(nm -D --defined-only "$OT/lib/arm64-v8a/libemucore.so" 2>/dev/null | awk '{print $3}' | grep '^Java_' | sort) \
            <(nm -D --defined-only "$TMP/lib/arm64-v8a/libemucore.so" 2>/dev/null | awk '{print $3}' | grep '^Java_' | sort) > "$TMP/jni.diff"
    check "libemucore exports the same JNI symbols as the original" test ! -s "$TMP/jni.diff"
  fi
  rm -rf "$OT"
fi

echo; [[ "$FAIL" -eq 0 ]] && echo "VERIFY: all checks passed" || echo "VERIFY: at least one check FAILED"
exit "$FAIL"
