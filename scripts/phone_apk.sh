#!/usr/bin/env bash
# Builds the phone app for a real phone (arm64) and the x86_64 emulator in one
# go, and installs on each attached device the build its CPU runs.
#
#   scripts/phone_apk.sh                       # debug-signed, arm64 + x64
#   scripts/phone_apk.sh --release-signed -b 59 --copy-to ~/Downloads
#   scripts/phone_apk.sh --emulator --install  # boot sk_phone headless, install
#
# Options:
#   -b, --build-number N   build number (a split APK's versionCode is 2000+N
#                          for arm64, 4000+N for x64)
#   --release-signed       sign with the upload key in $SKOTIQ_SIGNING_DIR
#                          (default ~/Documents/Nightshade-signing); the
#                          passwords are read from SIGNING-README.txt and
#                          never printed
#   --emulator             start AVD $SKOTIQ_AVD (default sk_phone) headless
#                          if no emulator is running, and wait for it to boot
#   --install              install on every attached device, matching its ABI
#   --copy-to DIR          copy the arm64 APK there as
#                          skotiq-<version>-arm64.apk
#   --skip-build           install or copy the APKs from the last build
#
# The emulator never opens a window (`-no-window`), so nothing appears on the
# desktop session.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mobile="$repo/apps/mobile"
out="$mobile/build/app/outputs/flutter-apk"
signing_dir="${SKOTIQ_SIGNING_DIR:-$HOME/Documents/Nightshade-signing}"
avd="${SKOTIQ_AVD:-sk_phone}"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"

build_number=""
release_signed=0
want_emulator=0
install=0
copy_to=""
skip_build=0

while (($#)); do
  case "$1" in
    -b | --build-number) build_number="$2"; shift 2 ;;
    --release-signed) release_signed=1; shift ;;
    --emulator) want_emulator=1; shift ;;
    --install) install=1; shift ;;
    --copy-to) copy_to="$2"; shift 2 ;;
    --skip-build) skip_build=1; shift ;;
    -h | --help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

boot_emulator() {
  if adb devices | grep -q '^emulator-[0-9]*[[:space:]]*device$'; then
    echo "An emulator is already running."
    return
  fi
  echo "Starting $avd headless..."
  nohup "$sdk/emulator/emulator" -avd "$avd" -gpu host -no-window \
    -no-audio -no-boot-anim >/dev/null 2>&1 &
  adb wait-for-device
  until [[ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]]; do
    sleep 2
  done
  echo "$avd booted."
}

build() {
  local args=(build apk --release --split-per-abi
    --target-platform "android-arm64,android-x64")
  [[ -n "$build_number" ]] && args+=(--build-number "$build_number")
  if ((release_signed)); then
    local readme="$signing_dir/SIGNING-README.txt"
    local password
    password="$(sed -n 's/^store\/key password: *//p' "$readme")"
    if [[ -z "$password" ]]; then
      echo "No password found in $readme" >&2
      exit 1
    fi
    (
      cd "$mobile"
      KEYSTORE_FILE="$signing_dir/nightshade-upload.jks" \
        KEYSTORE_PASSWORD="$password" KEY_PASSWORD="$password" \
        KEY_ALIAS="$(sed -n 's/^alias: *//p' "$readme")" \
        SKOTIQ_REQUIRE_RELEASE_SIGNING=true \
        flutter "${args[@]}"
    )
  else
    (cd "$mobile" && flutter "${args[@]}")
  fi
}

apk_for_abi() {
  case "$1" in
    arm64-v8a) echo "$out/app-arm64-v8a-release.apk" ;;
    x86_64) echo "$out/app-x86_64-release.apk" ;;
    *) echo "" ;;
  esac
}

install_all() {
  local serials failed=0
  serials="$(adb devices | awk 'NR > 1 && $2 == "device" { print $1 }')"
  if [[ -z "$serials" ]]; then
    echo "No device attached." >&2
    exit 1
  fi
  for serial in $serials; do
    local abi apk
    abi="$(adb -s "$serial" shell getprop ro.product.cpu.abi | tr -d '\r')"
    apk="$(apk_for_abi "$abi")"
    if [[ -z "$apk" || ! -f "$apk" ]]; then
      echo "$serial ($abi): no APK built for this CPU, skipped." >&2
      continue
    fi
    echo "$serial ($abi): installing $(basename "$apk")"
    local result
    result="$(adb -s "$serial" install -r "$apk" 2>&1)" || true
    echo "$result"
    if [[ "$result" != *Success* ]]; then
      if [[ "$result" == *UPDATE_INCOMPATIBLE* ]]; then
        echo "$serial: the installed app is signed with another key." \
          "Remove it first (adb -s $serial uninstall com.skotiq.mobile," \
          "which clears its data) or build with the same signing." >&2
      fi
      failed=1
    fi
  done
  return "$failed"
}

# Plain ifs: `set -e` does not reach into a function run as part of && or ||.
if ((want_emulator)); then boot_emulator; fi
if ((!skip_build)); then build; fi

if [[ -n "$copy_to" ]]; then
  version="$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' "$mobile/pubspec.yaml")"
  mkdir -p "$copy_to"
  cp "$out/app-arm64-v8a-release.apk" "$copy_to/skotiq-$version-arm64.apk"
  echo "Copied to $copy_to/skotiq-$version-arm64.apk"
fi

if ((install)); then install_all; fi
echo "Done."
