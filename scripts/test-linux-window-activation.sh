#!/usr/bin/env bash
# Native regression test. Run on Linux after a Tauri build --debug --no-bundle.
# Requires KWin Wayland (virtual backend), a session bus, and Zenity.
# Use --self-test to exercise the log assertion without a compositor or app.
set -euo pipefail

batch_titles() {
  local file=$1 offset=$2
  tail -c "+$((offset + 1))" -- "$file" |
    sed -nE 's/.* -> xdg_toplevel[@#][0-9]+\.set_title\("([^"]+ - Galley Pad)"\)$/\1/p'
}

check_batch_titles() {
  local file=$1 offset=$2 actual
  local expected=$'second.md - Galley Pad\nthird.md - Galley Pad'
  actual=$(batch_titles "$file" "$offset") || return 2
  if [[ $actual != "$expected" ]]; then
    printf 'Unexpected batch titles in %s\nExpected:\n%s\nActual:\n%s\n' \
      "$file" "$expected" "${actual:-<none>}" >&2
    tail -40 "$file" >&2
    return 1
  fi
}

self_test() (
  local state file offset
  state=$(mktemp -d)
  trap 'rm -rf "$state"' EXIT
  file="$state/pad.log"
  write_titles() {
    local title
    for title in "$@"; do
      printf '[123.456]  -> xdg_toplevel#42.set_title("%s - Galley Pad")\n' "$title"
    done
  }
  write_titles first.md second.md third.md >"$file"
  offset=$(wc -c <"$file")
  write_titles second.md third.md >>"$file"
  check_batch_titles "$file" "$offset"
  printf 'Accepted second.md -> third.md (ignoring titles before the batch)\n'

  reject_titles() {
    local name=$1 status=0
    shift
    write_titles first.md second.md third.md >"$file"
    write_titles "$@" >>"$file"
    check_batch_titles "$file" "$offset" 2>"$state/diagnostic" || status=$?
    if [[ $status != 1 ]] || ! grep -Fq 'Unexpected batch titles' "$state/diagnostic"; then
      printf 'Expected a title sequence mismatch for %s (got exit %s)\n' "$name" "$status" >&2
      cat "$state/diagnostic" >&2
      return 1
    fi
    printf 'Rejected %s\n' "$name"
  }
  reject_titles 'reversed order' third.md second.md
  reject_titles 'reordered batch ending on third.md' third.md second.md third.md
  reject_titles 'duplicate second.md' second.md second.md third.md
  reject_titles 'duplicate third.md after the expected pair' second.md third.md third.md
  reject_titles 'unexpected document' second.md other.md third.md
  reject_titles 'missing second.md despite a matching title before the batch' third.md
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

state=$(mktemp -d)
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
WAYLAND_DEBUG=client "$app" --open-existing "$state/first.md" >"$state/pad.log" 2>&1 &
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
# Wait for two new title events, then require exactly the expected ordered pair.
for ((attempt = 0; attempt < 150; attempt++)); do
  titles=$(batch_titles "$state/pad.log" "$batch_offset")
  if [[ $titles == *$'\n'* ]]; then
    break
  fi
  sleep .1
done
check_batch_titles "$state/pad.log" "$batch_offset"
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
# Include any later title events delivered before the restoration barrier.
check_batch_titles "$state/pad.log" "$batch_offset"
printf '%s\n' "Passed native KDE Wayland file batch and no-argument window restoration"
