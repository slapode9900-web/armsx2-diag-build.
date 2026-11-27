#!/usr/bin/env bash
# ============================================================================
# build-diag-apk.sh -- ARMSX2 2.9.6 DIAGNOSTIC build (experimental).
#
# Builds the tree in src_diag as a side-by-side app (com.armsx2.diag) so it never replaces the
# original ARMSX2. It changes no native code and no performance setting; the only difference from
# the original source is the CPU topology diagnostic on the About screen.
#
# It does NOT install anything. It only produces an APK and a build report.
#
# STATUS: this script was written and its pre-flight was exercised in a sandbox that has no
# Android toolchain. The build itself has NOT been run by the author. Treat the first run as the
# first real test.
#
# Usage (Linux or macOS, from the folder that contains src_diag):
#   CHECK_ONLY=1 ./build-diag-apk.sh     # only report which tools are missing, build nothing
#   ./build-diag-apk.sh                  # full build
#
# Optional environment:
#   SRC_DIAG     path to src_diag                       (default: ./src_diag)
#   SRC_PATCHED  path to src_patched; when set, the script proves the native tree is unchanged
#   ORIG_APK     path to the original APK; when set, the verify step compares native symbols
#   VC / VN      versionCode / versionName              (default 1796 / 2.9.6-diag1)
#   APK_ID       applicationId                          (default com.armsx2.diag)
#   APP_LABEL    launcher label                         (default "ARMSX2 Diag")
#   OUT_DIR      output folder                          (default ./diag_out)
#   PGO          optimize | none                        (default optimize if the profile exists)
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIAG="${SRC_DIAG:-$PWD/src_diag}"
ANDROID_DIR="$SRC_DIAG/platforms/android"
VC="${VC:-1796}"
VN="${VN:-2.9.6-diag1}"
APK_ID="${APK_ID:-com.armsx2.diag}"
APP_LABEL="${APP_LABEL:-ARMSX2 Diag}"
OUT_DIR="${OUT_DIR:-$PWD/diag_out}"
BASE_COMMIT="1e0baabf5db74087ce2a4e7c5673ada48059f0f9"   # commit named in the source zip comment

# Same values as the "a11" row of tools/build-release-targets.sh (the target the original APK used).
MINSDK=30
NDK_VERSION="29.0.14206865"
MARCH="armv8.2-a+fp16+dotprod"
CMAKE_VERSION="3.31.6"        # app/build.gradle.kts externalNativeBuild.cmake.version
COMPILE_SDK=37                # app/build.gradle.kts compileSdk

mkdir -p "$OUT_DIR"
STAMP="$(date +%Y%m%d_%H%M%S)"
LOG="$OUT_DIR/build_${STAMP}.log"
REPORT="$OUT_DIR/build_report_${STAMP}.txt"

say() { printf '%s\n' "$*" | tee -a "$LOG"; }

# ---------------------------------------------------------------------------------------------
# 1. Pre-flight: collect EVERY problem, then stop, so one run lists everything that is missing.
# ---------------------------------------------------------------------------------------------
MISSING=()
WARN=()

[[ -d "$ANDROID_DIR" ]] || MISSING+=("src_diag not found at $SRC_DIAG (set SRC_DIAG)")
[[ -f "$ANDROID_DIR/gradlew" ]] || MISSING+=("gradlew not found in $ANDROID_DIR")
[[ -f "$ANDROID_DIR/app/src/main/java/com/armsx2/diag/CpuTopologyDiagnostic.kt" ]] \
  || MISSING+=("diagnostic source missing: this is not the src_diag tree")
grep -q 'CpuDiagnosticCard()' "$ANDROID_DIR/app/src/main/java/com/armsx2/ui/about/AboutScreen.kt" 2>/dev/null \
  || MISSING+=("AboutScreen.kt does not call CpuDiagnosticCard(): this is not the src_diag tree")

# JDK 21 (gradle/gradle-daemon-jvm.properties: toolchainVersion=21). JDK, not just a JRE.
if command -v javac >/dev/null 2>&1; then
  JV="$(javac -version 2>&1 | awk '{print $2}' | cut -d. -f1)"
  [[ "${JV:-0}" -ge 21 ]] || MISSING+=("JDK 21+ required, found javac $JV")
else
  MISSING+=("JDK 21 required: javac not found (a JRE alone is not enough)")
fi

# Android SDK
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$SDK" || ! -d "$SDK" ]]; then
  MISSING+=("Android SDK not found: set ANDROID_HOME (or ANDROID_SDK_ROOT)")
else
  [[ -d "$SDK/platforms/android-$COMPILE_SDK" ]] \
    || WARN+=("SDK platform android-$COMPILE_SDK not installed yet: Gradle downloads it (needs network + accepted licenses)")
  [[ -d "$SDK/ndk/$NDK_VERSION" ]]               || MISSING+=("NDK $NDK_VERSION  ->  sdkmanager \"ndk;$NDK_VERSION\"")
  [[ -d "$SDK/cmake/$CMAKE_VERSION" ]]           || MISSING+=("CMake $CMAKE_VERSION  ->  sdkmanager \"cmake;$CMAKE_VERSION\"")
  [[ -d "$SDK/build-tools" ]] && [[ -n "$(ls -A "$SDK/build-tools" 2>/dev/null)" ]] \
    || WARN+=("no build-tools installed yet: Gradle will try to download them (needs network + accepted licenses)")
fi

# Optional pieces that change WHAT is built (reported, never faked)
command -v cargo >/dev/null 2>&1 \
  || WARN+=("cargo (Rust) not found: librashader (RetroArch shader chains) is built OUT. Not needed for the diagnostic.")
[[ -n "${DISCORD_SDK_DIR:-}" && -d "${DISCORD_SDK_DIR:-/nonexistent}" ]] \
  || WARN+=("DISCORD_SDK_DIR not set: the Discord integration (libarmsx2_discord / libdiscord_partner_sdk) is built OUT. Not needed.")
[[ -f "$ANDROID_DIR/pgo/armsx2.profdata" ]] \
  || WARN+=("pgo/armsx2.profdata not found: building with PGO=none")

# shaderc keeps its third-party sources out of the tree; they are fetched from GitHub (git-sync-deps),
# exactly as the project's own CI does before building.
SHADERC_DIR="$ANDROID_DIR/app/src/main/cpp/3rdparty/shaderc"
SHADERC_DEPS="$SHADERC_DIR/third_party/glslang"
FETCH_SHADERC_DEPS="${FETCH_SHADERC_DEPS:-1}"
if [[ ! -d "$SHADERC_DEPS" ]]; then
  if [[ "$FETCH_SHADERC_DEPS" == "1" ]]; then
    command -v python3 >/dev/null 2>&1 || MISSING+=("python3 (needed to fetch the shaderc dependencies)")
    command -v git     >/dev/null 2>&1 || MISSING+=("git (needed to fetch the shaderc dependencies)")
    WARN+=("shaderc third_party not present: it will be fetched from GitHub (needs network)")
  else
    MISSING+=("shaderc third_party is missing and FETCH_SHADERC_DEPS=0")
  fi
fi

# librashader is built by cargo when cargo exists; without the Android std the cargo step fails.
if command -v cargo >/dev/null 2>&1; then
  if command -v rustup >/dev/null 2>&1; then
    rustup target list --installed 2>/dev/null | grep -qx 'aarch64-linux-android' \
      || MISSING+=("Rust target aarch64-linux-android missing while cargo is installed  ->  rustup target add aarch64-linux-android")
  else
    WARN+=("cargo found without rustup: cannot verify the aarch64-linux-android target")
  fi
fi

# Prove the native tree is untouched (requirement: no native change)
if [[ -n "${SRC_PATCHED:-}" ]]; then
  if [[ -d "$SRC_PATCHED" ]]; then
    for d in pcsx2 common pcsx2-gsrunner 3rdparty platforms/android/app/src/main/cpp; do
      if ! diff -rq "$SRC_PATCHED/$d" "$SRC_DIAG/$d" >/dev/null 2>&1; then
        MISSING+=("native tree differs from src_patched in $d (must be identical)")
      fi
    done
  else
    MISSING+=("SRC_PATCHED=$SRC_PATCHED does not exist")
  fi
else
  WARN+=("SRC_PATCHED not set: native-unchanged check skipped")
fi

say "=== pre-flight ($(date '+%Y-%m-%d %H:%M:%S')) ==="
say "source      : $SRC_DIAG"
say "applicationId: $APK_ID   versionName: $VN   versionCode: $VC"
say "target      : minSdk=$MINSDK  ndk=$NDK_VERSION  march=$MARCH  (ARM64 / arm64-v8a only)"
for w in "${WARN[@]:-}"; do [[ -n "$w" ]] && say "WARN   : $w"; done
if [[ "${#MISSING[@]}" -gt 0 ]]; then
  for m in "${MISSING[@]}"; do say "MISSING: $m"; done
  say "RESULT: pre-flight FAILED (${#MISSING[@]} problem(s)). Nothing was built."
  exit 1
fi
say "RESULT: pre-flight OK"
[[ "${CHECK_ONLY:-0}" == "1" ]] && { say "CHECK_ONLY=1: stopping before the build."; exit 0; }

# ---------------------------------------------------------------------------------------------
# 2. Build (Gradle wrapper 9.4.1 is downloaded on first run; needs network once)
# ---------------------------------------------------------------------------------------------
if [[ ! -d "$SHADERC_DEPS" ]]; then
  say ""
  say "=== fetching shaderc third-party dependencies (git-sync-deps) ==="
  if ! ( cd "$ANDROID_DIR" && python3 app/src/main/cpp/3rdparty/shaderc/utils/git-sync-deps ) >> "$LOG" 2>&1 \
     || [[ ! -d "$SHADERC_DEPS" ]]; then
    say "FATAL: could not fetch the shaderc dependencies (see $LOG)"
    exit 3
  fi
  say "shaderc dependencies fetched"
fi

if [[ -z "${PGO:-}" ]]; then
  [[ -f "$ANDROID_DIR/pgo/armsx2.profdata" ]] && PGO=optimize || PGO=none
fi
PGO_ARGS=(-Parmsx2.pgo="$PGO")
[[ "$PGO" == "optimize" ]] && PGO_ARGS+=(-Parmsx2.pgoProfile="$ANDROID_DIR/pgo/armsx2.profdata")

BUILT="$ANDROID_DIR/app/build/outputs/apk/github/release/app-github-release.apk"
rm -f "$BUILT"

say ""
say "=== gradle :app:assembleGithubRelease (PGO=$PGO) ==="
START=$(date +%s)
set +e
"$ANDROID_DIR/gradlew" -p "$ANDROID_DIR" ":app:assembleGithubRelease" \
  "${PGO_ARGS[@]}" \
  -Parmsx2.minSdk="$MINSDK" \
  -Parmsx2.ndkVersion="$NDK_VERSION" \
  -Parmsx2.march="$MARCH" \
  -Parmsx2.versionCode="$VC" \
  -Parmsx2.versionName="$VN" \
  -Parmsx2.applicationId="$APK_ID" \
  -Parmsx2.channel=nightly \
  -Parmsx2.appLabel="$APP_LABEL" \
  -Parmsx2.commit="$BASE_COMMIT" \
  --console=plain --stacktrace 2>&1 | tee -a "$LOG"
GRADLE_RC=${PIPESTATUS[0]}
set -e
END=$(date +%s)

# ---------------------------------------------------------------------------------------------
# 3. Result and report. A build only counts as successful if Gradle exited 0 AND the APK exists.
# ---------------------------------------------------------------------------------------------
{
  echo "ARMSX2 diagnostic build report ($STAMP)"
  echo "source        : $SRC_DIAG"
  echo "applicationId : $APK_ID   versionName: $VN   versionCode: $VC"
  echo "target        : minSdk=$MINSDK ndk=$NDK_VERSION march=$MARCH PGO=$PGO"
  echo "base commit   : $BASE_COMMIT (diagnostic changes on top of it)"
  echo "gradle exit   : $GRADLE_RC"
  echo "elapsed       : $((END - START)) s"
  echo "java          : $(javac -version 2>&1 | head -1)"
  echo "cargo         : $(cargo --version 2>/dev/null || echo 'not installed -> librashader built out')"
  echo "ndk dir       : ${SDK}/ndk/${NDK_VERSION}"
  for w in "${WARN[@]:-}"; do [[ -n "$w" ]] && echo "warning       : $w"; done
} > "$REPORT"

if [[ "$GRADLE_RC" -ne 0 || ! -f "$BUILT" ]]; then
  echo "RESULT        : BUILD FAILED (gradle exit $GRADLE_RC, apk present: $([[ -f "$BUILT" ]] && echo yes || echo no))" | tee -a "$REPORT" "$LOG"
  echo "see log       : $LOG" | tee -a "$REPORT"
  exit 2
fi

FINAL="$OUT_DIR/ARMSX2-${VN}-a11-armv8.2-sdk${MINSDK}.apk"
cp -f "$BUILT" "$FINAL"
( cd "$OUT_DIR" && sha256sum "$(basename "$FINAL")" > "$(basename "$FINAL").sha256" )
{
  echo "RESULT        : BUILD SUCCESSFUL"
  echo "apk           : $FINAL"
  echo "size (bytes)  : $(stat -c%s "$FINAL" 2>/dev/null || stat -f%z "$FINAL")"
  echo "sha256        : $(sha256sum "$FINAL" 2>/dev/null | cut -d' ' -f1 || shasum -a 256 "$FINAL" | cut -d' ' -f1)"
  echo "signing       : Gradle's own signing config (debug keystore unless armsx2_keystore.properties exists)"
  echo "NOT INSTALLED : this script never installs anything"
  echo "native libs in the APK:"
  unzip -l "$FINAL" 'lib/*' | awk '$4 ~ /\.so$/ {printf "  %s (%s bytes)\n",$4,$1}'
} | tee -a "$REPORT" "$LOG"
echo "next          : run verify-diag-apk.sh \"$FINAL\"" | tee -a "$REPORT"
