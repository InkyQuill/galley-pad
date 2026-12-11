#!/usr/bin/env bash
# Native regression test. Run on Linux after a Tauri build --debug --no-bundle.
# Requires KWin Wayland (virtual backend), a session bus, and Zenity.
# Use --self-test to exercise the log assertion without a compositor or app.
set -euo pipefail

batch_requests() {
  local file=$1 offset=$2
  tail -c "+$((offset + 1))" -- "$file" |
    sed -n 's/^GPAD delivered Markdown open: //p'
}

check_batch_requests() {
  local file=$1 offset=$2 dir=$3 actual expected
  printf -v expected '"%s/second.md"\n"%s/third.md"' "$dir" "$dir"
  actual=$(batch_requests "$file" "$offset") || return 2
  if [[ $actual != "$expected" ]]; then
    printf 'Unexpected batch open requests in %s\nExpected:\n%s\nActual:\n%s\n' \
      "$file" "$expected" "${actual:-<none>}" >&2
    tail -40 "$file" >&2
    return 1
  fi
}

self_test() (
  local state file offset fixture_dir=/fixture
  state=$(mktemp -d)
  trap 'rm -rf "$state"' EXIT
  file="$state/pad.log"
  write_requests() {
    local name
    for name in "$@"; do
      printf 'GPAD delivered Markdown open: "%s/%s"\n' "$fixture_dir" "$name"
    done
  }
  write_requests first.md second.md third.md >"$file"
  offset=$(wc -c <"$file")
  write_requests second.md third.md >>"$file"
  check_batch_requests "$file" "$offset" "$fixture_dir"
  printf 'Accepted second.md -> third.md (ignoring requests before the batch)\n'

  reject_requests() {
    local name=$1 status=0
    shift
    write_requests first.md second.md third.md >"$file"
    write_requests "$@" >>"$file"
    check_batch_requests "$file" "$offset" "$fixture_dir" 2>"$state/diagnostic" || status=$?
    if [[ $status != 1 ]] || ! grep -Fq 'Unexpected batch open requests' "$state/diagnostic"; then
      printf 'Expected an open-request sequence mismatch for %s (got exit %s)\n' "$name" "$status" >&2
      cat "$state/diagnostic" >&2
      return 1
    fi
    printf 'Rejected %s\n' "$name"
  }
  reject_requests 'reversed order' third.md second.md
  reject_requests 'reordered batch ending on third.md' third.md second.md third.md
  reject_requests 'duplicate second.md' second.md second.md third.md
  reject_requests 'duplicate third.md after the expected pair' second.md third.md third.md
  reject_requests 'unexpected document' second.md other.md third.md
  reject_requests 'missing second.md despite a matching request before the batch' third.md
)

if [[ ${1:-} == --self-test ]]; then
  self_test
  exit
fi

if [[ ${1:-} != --isolated ]]; then
  exec dbus-run-session -- bash "$0" --isolated "$(realpath "${1:-src-tauri/target/debug/gpad}")"
fi
app=$2
test -x "$app"

state=$(mktemp -d /tmp/gpad-test.XXXXXXXX)
cleanup() {
  local -a pids
  mapfile -t pids < <(jobs -pr)
  if (( ${#pids[@]} )); then
    kill "${pids[@]}" 2>/dev/null || true
    wait || true
  fi
  rm -rf "$state"
}
trap cleanup EXIT
export XDG_RUNTIME_DIR="$state/runtime" XDG_CONFIG_HOME="$state/config"
export XDG_DATA_HOME="$state/data" XDG_CACHE_HOME="$state/cache"
export WAYLAND_DISPLAY=gpad-test GDK_BACKEND=wayland
unset DISPLAY DESKTOP_STARTUP_ID XDG_ACTIVATION_TOKEN
mkdir -m 700 "$XDG_RUNTIME_DIR"
QT_FORCE_STDERR_LOGGING=1 QT_LOGGING_RULES="kwin_scripting.debug=true" \
  kwin_wayland --virtual --socket "$WAYLAND_DISPLAY" --no-lockscreen --no-kactivities >"$state/kwin.log" 2>&1 &

await_log() {
  local file=$1 pattern=$2
  for ((attempt = 0; attempt < 150; attempt++)); do
    if grep -Fq -- "$pattern" "$file"; then
      return
    fi
    sleep .1
  done
  printf 'Missing %s in %s\n' "$pattern" "$file" >&2
  tail -40 "$file" >&2
  return 1
}

for ((attempt = 0; attempt < 150; attempt++)); do
  if [[ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]]; then
    break
  fi
  sleep .1
done
printf '# first\n' >"$state/first.md"
printf '# second\n' >"$state/second.md"
printf '# third\n' >"$state/third.md"
GALLEY_PAD_TRACE_MARKDOWN_OPENS=1 WAYLAND_DEBUG=client "$app" --open-existing "$state/first.md" >"$state/pad.log" 2>&1 &
await_log "$state/pad.log" 'set_title("first.md - Galley Pad")'
zenity --info --title "Focus blocker" --text "Focus blocker" >"$state/blocker.log" 2>&1 &

run_script() {
  local name=$1 script=$2
  printf '%s\n' "$script" >"$state/$name.js"
  gdbus call --session --dest org.kde.KWin --object-path /Scripting \
    --method org.kde.kwin.Scripting.loadScript "$state/$name.js" "$name" >/dev/null
  gdbus call --session --dest org.kde.KWin --object-path /Scripting \
    --method org.kde.kwin.Scripting.start >/dev/null
}

run_script covered '
  function check() {
    if (workspace.activeWindow?.caption === "Focus blocker") print("GPAD covered");
  }
  workspace.windowActivated.connect(check);
  check();
'
await_log "$state/kwin.log" "GPAD covered"
batch_offset=$(wc -c <"$state/pad.log")
"$app" --open-existing "$state/second.md" "$state/third.md"
# Wait for the native queue to deliver the requests, even if a duplicate never changes the title.
for ((attempt = 0; attempt < 150; attempt++)); do
  requests=$(batch_requests "$state/pad.log" "$batch_offset")
  if [[ $requests == *$'\n'* ]]; then
    break
  fi
  sleep .1
done
check_batch_requests "$state/pad.log" "$batch_offset" "$state"
await_log "$state/pad.log" 'set_title("third.md - Galley Pad")'
run_script minimize '
  const pad = workspace.windowList().find(w => w.caption === "third.md - Galley Pad");
  if (workspace.activeWindow === pad) {
    print("GPAD batch focused");
    pad.minimized = true;
    if (pad.minimized) print("GPAD minimized");
  }
'
await_log "$state/kwin.log" "GPAD batch focused"
await_log "$state/kwin.log" "GPAD minimized"

"$app"
run_script restored '
  function check() {
    const active = workspace.activeWindow;
    if (active?.caption === "third.md - Galley Pad" && !active.minimized) print("GPAD restored");
  }
  workspace.windowActivated.connect(check);
  check();
'
await_log "$state/kwin.log" "GPAD restored"
# Include any later requests delivered before the restoration barrier.
check_batch_requests "$state/pad.log" "$batch_offset" "$state"
printf '%s\n' "Passed native KDE Wayland file batch and no-argument window restoration"
