#!/bin/bash
# Installed harness copied by the trusted host. Never take commands from PR source.
set -euo pipefail
umask 077

action=$1
sha=$2
nonce=$3
[[ "$sha" =~ ^[0-9a-f]{40}$ && "$nonce" =~ ^[0-9a-f]{32}$ && $EUID == 0 ]]
input="/private/var/tmp/panejet-input-$nonce"
work="$input/claim"

status() {
  if [[ -f "$work/result" ]]; then
    /bin/cat "$work/result"
  elif [[ -f "$work/fenced" ]]; then
    printf 'FENCED %s\n' "$nonce"
  elif [[ ! -d "$work" ]]; then
    printf 'UNCLAIMED %s\n' "$nonce"
  elif [[ -f "$work/pid" ]]; then
    read -r pid <"$work/pid"
    expected="/bin/bash $input/guest-control.sh run $sha $nonce"
    if [[ "$pid" =~ ^[0-9]+$ && $(/bin/ps -ww -p "$pid" -o uid=,command=) =~ ^[[:space:]]*0[[:space:]]+(.*)$ &&
      "${BASH_REMATCH[1]}" == "$expected" ]]; then
      printf 'RUNNING %s\n' "$nonce"
    else
      printf 'CLAIMED %s\n' "$nonce"
    fi
  else
    printf 'CLAIMED %s\n' "$nonce"
  fi
}

case "$action" in
  launch)
    # launchd owns the worker after submission, including if prlctl loses its reply.
    /bin/launchctl submit -l "org.panejet.ci.$nonce" -- \
      /bin/bash "$input/guest-control.sh" run "$sha" "$nonce"
    ;;
  run)
    # One atomic, permanent claim. Only its owner may publish a result.
    /bin/mkdir -m 711 "$work"
    printf '%s\n' "$$" >"$work/pid.tmp"
    /bin/mv "$work/pid.tmp" "$work/pid"
    /bin/sync
    code=0
    /bin/bash "$input/guest.sh" "$sha" "$input/source.git" "$work" \
      >"$work/harness.log" 2>&1 || code=$?
    stage=none
    if [[ -f "$work/failed-stage" ]]; then
      read -r stage <"$work/failed-stage"
    fi
    printf 'RESULT %s %s %s %s\n' "$nonce" "$sha" "$code" "$stage" >"$work/result.tmp"
    /bin/sync
    /bin/ln "$work/result.tmp" "$work/result"
    ;;
  status)
    status
    ;;
  fence)
    # Compete for the same one-shot claim. A delayed launch cannot start
    # after a fence wins, and a fence cannot change a worker's claim or result.
    if /bin/mkdir -m 711 "$work" 2>/dev/null; then
      : >"$work/fenced"
      /bin/sync
    fi
    status
    ;;
  manifest|log)
    [[ -f "$work/result" ]]
    case "$4" in
      harness) log="$work/harness.log" ;;
      xcode|metal|checkout|ghosttykit|release|architectures|ghosttytests|summary)
        log="$work/logs/$4.log" ;;
      *) exit 2 ;;
    esac
    if [[ "$action" == log ]]; then
      /bin/cat "$log"
    elif [[ -f "$log" ]]; then
      /usr/bin/shasum -a 256 "$log"
    else
      printf 'ABSENT\n'
    fi
    ;;
  *) exit 2 ;;
esac
