#!/bin/bash
set -euo pipefail
umask 077

sha=$1
source=$2
work=$3
home=/Users/ciuser
cache=$home/PaneJetOffline
tools=/opt/panejet-ci
developer=$tools/root-xcode/Xcode.app/Contents/Developer

[[ $(/usr/bin/id -u) == 0 && $(/usr/bin/uname -m) == arm64 ]]
[[ $(/usr/bin/stat -f %Su /dev/console) == ciuser ]]
uid=$(/usr/bin/id -u ciuser)
membership_status=0
membership=$(/usr/sbin/dseditgroup -o checkmember -m ciuser admin) || membership_status=$?
[[ "$membership_status" == 67 && "$membership" == 'no ciuser is NOT a member of admin' ]]

/usr/bin/install -d -m 700 -o ciuser "$work/job"
/bin/mkdir "$work/logs"
[[ $(/usr/bin/stat -f %Su "$developer/usr/bin/xcodebuild") == root ]]
[[ -x "$developer/usr/bin/xcodebuild" ]]

as_ciuser() {
  /bin/launchctl asuser "$uid" /usr/bin/sudo -u ciuser /usr/bin/env -i \
    HOME="$home" USER=ciuser LOGNAME=ciuser LC_ALL=C \
    PATH="$tools/zig:$tools/gettext-portable/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    DEVELOPER_DIR="$developer" ZIG_GLOBAL_CACHE_DIR="$cache/zig-global" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
    "$@"
}

stage() {
  local name=$1 code=0
  shift
  as_ciuser "$@" >"$work/logs/$name.log" 2>&1 || code=$?
  if (( code != 0 )); then
    printf '%s\n' "$name" >"$work/failed-stage"
    printf 'Guest stage failed: %s\n' "$name" >&2
    exit "$code"
  fi
}

[[ $(as_ciuser /bin/launchctl managername) == Aqua ]]
[[ $(as_ciuser "$tools/zig/zig" version) == 0.17.1 ]]
stage xcode /usr/bin/xcodebuild -version
read -r _ xcode_version <"$work/logs/xcode.log"
IFS=. read -r major minor _ <<<"$xcode_version"
[[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]]
(( major > 26 || (major == 26 && minor >= 5) ))
stage metal /usr/bin/xcrun metal --version
stage checkout /usr/bin/git -c core.hooksPath=/dev/null -c "safe.directory=$source" clone \
  --no-local --no-recurse-submodules "$source" "$work/job/source"
cd "$work/job/source"
[[ $(as_ciuser /usr/bin/git rev-parse HEAD) == "$sha" ]]

version=$(/usr/bin/sed -nE 's/^[[:space:]]*\.version = "([^"]+)",/\1/p' build.zig.zon)
[[ "$version" =~ ^[a-zA-Z0-9.+-]+$ ]]
stage ghosttykit "$tools/zig/zig" build -Doptimize=fast -Demit-macos-app=false \
  "-Dversion-string=$version"

xcode=(-project macos/Ghostty.xcodeproj -scheme Ghostty
  -derivedDataPath "$work/job/DerivedData"
  -clonedSourcePackagesDirPath "$cache/SourcePackages"
  -disableAutomaticPackageResolution -skipPackageUpdates)
stage release /usr/bin/xcodebuild "${xcode[@]}" -configuration ReleaseLocal \
  -destination 'generic/platform=macOS' "SYMROOT=$PWD/macos/build" \
  ENABLE_CODE_COVERAGE=NO "GHOSTTY_COMMIT=$sha" build
binary=macos/build/ReleaseLocal/PaneJet.app/Contents/MacOS/ghostty
stage architectures /usr/bin/lipo -archs "$binary"
architectures=$(/bin/cat "$work/logs/architectures.log")
[[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]]

result="$work/job/GhosttyTests.xcresult"
stage ghosttytests /usr/bin/xcodebuild "${xcode[@]}" -configuration Debug \
  -destination 'platform=macOS,arch=arm64' "SYMROOT=$PWD/macos/build" \
  -parallel-testing-enabled NO -only-testing:GhosttyTests -resultBundlePath "$result" test
stage summary /usr/bin/xcrun xcresulttool get test-results summary --path "$result" --format json
