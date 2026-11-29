#!/usr/bin/env bash
# Two-way text clipboard sync between this laptop and dorm-dev over SSH, so
# Ctrl+V works across the Moonlight stream. Moonlight's own paste types text
# as Ctrl+Shift+U Unicode sequences, which most Linux apps do not accept.
# Entries marked by password managers (x-kde-passwordManagerHint) stay local.
# Remote commands are built locally and expanded by dorm-dev's shell.
# shellcheck disable=SC2016,SC2029
set -u

if [[ -z ${WAYLAND_DISPLAY:-} ]]; then
    echo 'WAYLAND_DISPLAY is unset; waiting for the desktop session.' >&2
    exit 1
fi

host=${DORM_DEV_HOST:-dorm-dev}
state=${XDG_RUNTIME_DIR:?}/dorm-dev-clipboard
mkdir -p "$state"
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=30
          -o ControlMaster=auto -o "ControlPath=$state/ssh" -o ControlPersist=10m)
remote_env='export XDG_RUNTIME_DIR=/run/user/$(id -u); for s in "$XDG_RUNTIME_DIR"/wayland-[0-9]; do [ -S "$s" ] && export WAYLAND_DISPLAY=${s##*/}; done'
# Copy as plain text so wl-copy does not infer a type such as text/html.
text_type='text/plain;charset=utf-8'

# Each side decides what to send from wl-paste --watch's CLIPBOARD_STATE, which
# describes the same offer as the data. wl-clipboard 2.3 added the sensitive
# state; older releases report password-manager entries as data, so both
# machines must have 2.3 or later. Exit status 78 stops the service restarting.
min_version=2.3
version_ok='v=$(wl-paste --version 2>/dev/null | sed -n "1s/^wl-clipboard //p"); [ -n "$v" ] && printf "%s\n" '"$min_version"' "$v" | sort -VC'

# Each side's watcher also sees the copies the other direction makes. These
# files queue those expected echoes as "time hash" lines, oldest first. An echo
# not seen within echo_ttl seconds was missed and no longer suppresses a copy.
echo_ttl=30
expect_local=$state/expect-local
expect_remote=$state/expect-remote
lock=$state/lock
started=$state/started
ready=$state/ready

# Queue hash $2 in file $1.
expect() {
    ( flock 9; printf '%s %s\n' "$(date +%s)" "$2" >> "$1" ) 9>"$lock"
}

# Succeed if hash $2 is queued in file $1, dropping it, the older entries
# (echoes arrive in order, so an older one still queued was missed), and
# expired ones. A failed copy restarts the sync, which clears both queues.
consume() {
    ( flock 9
      [[ -f $1 ]] || exit 1
      now=$(date +%s) hit=0 keep=()
      while read -r t h; do
          (( now - t <= echo_ttl )) || continue
          if (( ! hit )) && [[ $h == "$2" ]]; then
              hit=1 keep=()
          else
              keep+=("$t $h")
          fi
      done < "$1"
      if (( ${#keep[@]} )); then printf '%s\n' "${keep[@]}" > "$1"; else : > "$1"; fi
      (( hit ))
    ) 9>"$lock"
}

# End the whole sync so systemd restarts it; wl-paste ignores a failed command.
fail() {
    echo "$1" >&2
    kill -TERM "$DORM_DEV_CLIPBOARD_PID" 2>/dev/null
    exit 1
}

# Send one laptop clipboard offer (stdin) to dorm-dev. Run by wl-paste --watch;
# anything but plain data, including password-manager entries, stays local.
# Reading and sending have time limits, so a stalled clipboard source or SSH
# command fails the push and restarts the sync instead of blocking it.
push() {
    local tmp sum
    touch "$started"
    if [[ ${CLIPBOARD_STATE:-} != data ]]; then
        timeout 30 cat > /dev/null || fail 'Reading the laptop clipboard timed out.'
        touch "$ready"
        return
    fi
    tmp=$(mktemp "$state/push.XXXXXX")
    if ! timeout 30 cat > "$tmp"; then
        rm -f "$tmp"
        fail 'Reading the laptop clipboard timed out.'
    fi
    sum=$(sha256sum < "$tmp")
    sum=${sum%% *}
    if [[ -s $tmp ]] && ! consume "$expect_local" "$sum"; then
        expect "$expect_remote" "$sum"
        if ! timeout 60 ssh "${ssh_opts[@]}" "$host" "$remote_env; wl-copy --type '$text_type' >/dev/null 2>&1" < "$tmp"; then
            rm -f "$tmp"
            fail 'Sending the clipboard to dorm-dev failed.'
        fi
    fi
    rm -f "$tmp"
    touch "$ready"
}

# Copy each dorm-dev clipboard offer (one base64 line each) to the laptop.
# dorm-dev's wl-paste sends an empty line for anything but plain data. Its
# callback encodes the whole offer before printing it, and if reading stalls it
# stops wl-paste ($PPID), which ends SSH and so restarts the sync.
pull() {
    local line tmp sum
    ssh "${ssh_opts[@]}" "$host" "$remote_env; if ! { $version_ok; }; then echo 'dorm-dev needs wl-clipboard $min_version or later.' >&2; exit 78; fi; exec wl-paste --no-newline --type text --watch sh -c 'if [ \"\${CLIPBOARD_STATE:-}\" = data ]; then d=\$(timeout 30 base64 -w0) || { kill \$PPID; exit 1; }; printf \"%s\\n\" \"\$d\"; else timeout 30 cat >/dev/null || { kill \$PPID; exit 1; }; echo; fi'" |
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        tmp=$(mktemp "$state/pull.XXXXXX")
        printf '%s' "$line" | base64 -d > "$tmp"
        sum=$(sha256sum < "$tmp")
        sum=${sum%% *}
        if [[ -s $tmp ]] && ! consume "$expect_remote" "$sum"; then
            expect "$expect_local" "$sum"
            if ! timeout 30 wl-copy --type "$text_type" < "$tmp"; then
                rm -f "$tmp"
                fail 'Copying the dorm-dev clipboard here failed or timed out.'
            fi
        fi
        rm -f "$tmp"
    done
    return "${PIPESTATUS[0]}"
}

if [[ ${1:-} == push ]]; then
    push
    exit
fi

if ! sh -c "$version_ok"; then
    echo "This machine needs wl-clipboard $min_version or later." >&2
    exit 78
fi

# Check dorm-dev too before anything is sent; the watcher command repeats the
# check for each connection.
timeout 30 ssh "${ssh_opts[@]}" "$host" "$remote_env; if { $version_ok; }; then exit 0; else exit 78; fi"
case $? in
    0) ;;
    78) echo "dorm-dev needs wl-clipboard $min_version or later." >&2; exit 78 ;;
    *) echo 'dorm-dev is unreachable or did not answer.' >&2; exit 1 ;;
esac

rm -f "$expect_local" "$expect_remote" "$started" "$ready"
export DORM_DEV_CLIPBOARD_PID=$$
trap 'exit 1' TERM
trap 'kill $(jobs -p) 2>/dev/null' EXIT
wl-paste --no-newline --type text --watch "$0" push &
watcher=$!
# The watcher runs push at once unless the clipboard holds no text. When it
# does, pull only after that push finishes, so dorm-dev takes the laptop's
# clipboard at startup. Push finishes within its time limits or ends the
# script; a push that starts after this wait is an ordinary later copy.
for _ in {1..20}; do
    [[ -e $started ]] && break
    sleep 0.1
done
if [[ -e $started ]]; then
    while [[ ! -e $ready ]]; do
        kill -0 "$watcher" 2>/dev/null || exit 1
        sleep 0.1
    done
fi
pull &
# Stop when either direction ends; the service restarts the sync.
wait -n
