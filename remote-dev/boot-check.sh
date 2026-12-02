#!/bin/bash
# Installed as /usr/local/bin/dorm-dev-boot-check and run once per boot by
# dorm-dev-boot-check.service. Checks that the auto-login desktop, Sunshine,
# and T3 came up, and repairs them if not. Exits 1 if something is still
# broken, so it shows in `systemctl --failed`.
set -u
user=wste
uid=$(id -u "$user")
sunshine=app-dev.lizardbyte.app.Sunshine.service
failed=0

uctl() { systemctl --user -M "$user@" "$@"; }
wait_for() {
    local secs=$1
    shift
    for ((i = 0; i < secs; i++)); do
        "$@" && return 0
        sleep 1
    done
    return 1
}
hyprland_up() { pgrep -u "$user" -x Hyprland >/dev/null; }
hypr() {
    local lock sig
    # The live instance holds hyprland.lock; an aborted one leaves only a log.
    lock=$(ls -t "/run/user/$uid"/hypr/*/hyprland.lock 2>/dev/null | head -1)
    [[ -n $lock ]] || return 1
    sig=$(basename "$(dirname "$lock")")
    runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" \
        HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl "$@"
}
# Sunshine's start-up encoder probe succeeded in its current invocation.
sunshine_ready() {
    local id
    id=$(uctl show -p InvocationID --value "$sunshine") || return 1
    [[ -n $id ]] &&
        journalctl -q -o cat "_SYSTEMD_INVOCATION_ID=$id" | grep -q 'Found H.264 encoder'
}

if ! wait_for 120 hyprland_up; then
    echo "Hyprland did not start; rerunning greetd's auto-login."
    rm -f /run/greetd.run
    systemctl restart greetd
    wait_for 90 hyprland_up || {
        echo "Hyprland is still not running."
        failed=1
    }
fi

if hyprland_up; then
    # Hyprland's start hook restarts Sunshine after a 5 s ExecStartPre.
    if ! wait_for 60 sunshine_ready; then
        echo "Sunshine has not found a display; turning the panel on and restarting it."
        hypr dispatch "hl.dsp.dpms({action = 'on'})"
        uctl restart "$sunshine"
        wait_for 30 sunshine_ready || {
            echo "Sunshine still cannot capture the display."
            failed=1
        }
    fi
fi

if ! uctl is-active -q t3code.service; then
    echo "t3code.service is not running; restarting it."
    uctl restart t3code.service
    wait_for 30 uctl is-active -q t3code.service || {
        echo "t3code.service is still not running."
        failed=1
    }
fi

((failed)) || echo "Hyprland, Sunshine, and T3 are up."
exit "$failed"
