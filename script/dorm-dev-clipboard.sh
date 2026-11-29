#!/usr/bin/env bash
# Two-way text clipboard sync between this laptop and dorm-dev over SSH, so
# Ctrl+V works across the Moonlight stream. Moonlight's own paste types text
# as Ctrl+Shift+U Unicode sequences, which most Linux apps do not accept.
# Entries marked by password managers (x-kde-passwordManagerHint) stay local;
# this needs wl-clipboard 2.3 or later on both machines for CLIPBOARD_STATE.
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

# Each side's watcher sees the copy the other direction just made. These files
# hold the hash of that one expected echo, so it is skipped once and a later
# copy of the same text still syncs.
expect_local=$state/expect-local
expect_remote=$state/expect-remote
ready=$state/ready

# Succeed, and forget the hash, if $2 is the echo expected in file $1.
consume() {
    [[ $2 == "$(cat "$1" 2>/dev/null)" ]] && rm -f "$1"
}

# Send one laptop clipboard offer (stdin) to dorm-dev. Run by wl-paste --watch,
# whose CLIPBOARD_STATE describes the same offer as stdin; anything but plain
# data, including password-manager entries (sensitive), stays local.
push() {
    local tmp sum status=0
    if [[ ${CLIPBOARD_STATE:-} == data ]]; then
        tmp=$(mktemp "$state/push.XXXXXX")
        cat > "$tmp"
        sum=$(sha256sum < "$tmp")
        if [[ -s $tmp ]] && ! consume "$expect_local" "$sum"; then
            printf '%s\n' "$sum" > "$expect_remote"
            if ! ssh "${ssh_opts[@]}" "$host" "$remote_env; wl-copy >/dev/null 2>&1" < "$tmp"; then
                rm -f "$expect_remote"
                status=1
            fi
        fi
        rm -f "$tmp"
    else
        cat > /dev/null
    fi
    touch "$ready"
    # wl-paste ignores a failed command, so end the whole sync instead.
    if (( status )); then
        kill -TERM "$DORM_DEV_CLIPBOARD_PID" 2>/dev/null
    fi
    return "$status"
}

# Copy each dorm-dev clipboard offer (one base64 line each) to the laptop.
# dorm-dev's wl-paste sends an empty line for anything but plain data.
pull() {
    local line tmp sum
    ssh "${ssh_opts[@]}" "$host" "$remote_env; exec wl-paste --no-newline --type text --watch sh -c 'if [ \"\${CLIPBOARD_STATE:-}\" = data ]; then base64 -w0; else cat >/dev/null; fi; echo'" |
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        tmp=$(mktemp "$state/pull.XXXXXX")
        printf '%s' "$line" | base64 -d > "$tmp"
        sum=$(sha256sum < "$tmp")
        if [[ -s $tmp ]] && ! consume "$expect_remote" "$sum"; then
            printf '%s\n' "$sum" > "$expect_local"
            if ! wl-copy < "$tmp"; then
                rm -f "$expect_local" "$tmp"
                exit 1
            fi
        fi
        rm -f "$tmp"
    done
}

if [[ ${1:-} == push ]]; then
    push
    exit
fi

rm -f "$expect_local" "$expect_remote" "$ready"
export DORM_DEV_CLIPBOARD_PID=$$
trap 'exit 1' TERM
trap 'kill $(jobs -p) 2>/dev/null' EXIT
# wl-paste --watch first runs push for the current laptop clipboard. Start
# pulling after that, so dorm-dev takes the laptop's clipboard at startup.
wl-paste --no-newline --type text --watch "$0" push &
for _ in {1..150}; do
    [[ -e $ready ]] && break
    sleep 0.1
done
pull &
# Stop when either direction ends; the service restarts the sync.
wait -n
