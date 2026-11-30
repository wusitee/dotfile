#!/bin/sh
set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
SKILLS_SRC="$REPO_ROOT/agents/skills"
case "${HOME:?}" in
    /) HOME_DIR=/ ;;
    *) HOME_DIR=${HOME%/} ;;
esac
HOME_REAL=$(CDPATH='' cd -- "$HOME_DIR" && pwd -P)
HUB_DIR="$HOME_REAL/.agents/skills"

if [ ! -d "$SKILLS_SRC" ]; then
    echo "error: missing shared skills directory: $SKILLS_SRC" >&2
    exit 1
fi

errors=0

rel_target() {
    real_link_dir=$1
    target_path=$2
    realpath -s --relative-to="$real_link_dir" -- "$target_path" 2>/dev/null || printf '%s\n' "$target_path"
}

ensure_symlink() {
    link_path=$1
    logical_target=$2
    expected_real=$3
    link_dir=$(dirname -- "$link_path")

    if [ -L "$link_path" ]; then
        current_real=$(readlink -f -- "$link_path" 2>/dev/null || true)
        if [ "$current_real" = "$expected_real" ]; then
            return 0
        fi
        echo "conflict: $link_path points to $(readlink -- "$link_path") (expected $expected_real)" >&2
        errors=1
        return 1
    fi

    if [ -e "$link_path" ]; then
        echo "conflict: $link_path exists and is not a symlink" >&2
        errors=1
        return 1
    fi

    if ! mkdir -p -- "$link_dir"; then
        errors=1
        return 1
    fi

    real_link_dir=$(CDPATH='' cd -- "$link_dir" && pwd -P) || {
        errors=1
        return 1
    }
    desired_target=$(rel_target "$real_link_dir" "$logical_target")

    if ! ln -s -- "$desired_target" "$link_path"; then
        errors=1
        return 1
    fi
    echo "linked: $link_path -> $desired_target"
}

is_managed_target() {
    skills_dest=$1
    raw_target=$2

    case "$raw_target" in
        /*) candidate=$raw_target ;;
        *) candidate="$skills_dest/$raw_target" ;;
    esac

    logical_resolved=$(realpath -s -m -- "$candidate" 2>/dev/null || printf '%s\n' "$candidate")
    real_resolved=$(realpath -m -- "$candidate" 2>/dev/null || printf '%s\n' "$candidate")

    case "$logical_resolved" in
        "$HUB_DIR"/*|"$HOME_DIR/.agents/skills"/*|"$SKILLS_SRC"/*) return 0 ;;
    esac
    case "$real_resolved" in
        "$HUB_DIR"/*|"$HOME_DIR/.agents/skills"/*|"$SKILLS_SRC"/*) return 0 ;;
    esac
    return 1
}

sync_per_skill_dir() {
    harness_root=$1
    skills_dest=$2

    if [ ! -d "$harness_root" ]; then
        echo "skipped: $harness_root not present"
        return 0
    fi

    if [ -L "$skills_dest" ] || { [ -e "$skills_dest" ] && [ ! -d "$skills_dest" ]; }; then
        echo "conflict: $skills_dest must be a real directory (not a symlink or file)" >&2
        errors=1
        return 1
    fi

    if ! mkdir -p -- "$skills_dest"; then
        errors=1
        return 1
    fi

    real_skills_dest=$(CDPATH='' cd -- "$skills_dest" && pwd -P) || {
        errors=1
        return 1
    }

    # Prune stale symlinks that previously pointed into the shared skills store.
    for entry in "$skills_dest"/*; do
        [ -L "$entry" ] || continue
        raw_target=$(readlink -- "$entry")
        if is_managed_target "$real_skills_dest" "$raw_target" && [ ! -f "$entry/SKILL.md" ]; then
            if rm -- "$entry"; then
                echo "pruned: $entry"
            else
                errors=1
            fi
        fi
    done

    # Link every valid shared skill into this harness's skills directory.
    for skill_dir in "$SKILLS_SRC"/*; do
        [ -d "$skill_dir" ] && [ -f "$skill_dir/SKILL.md" ] || continue
        skill_name=$(basename -- "$skill_dir")
        ensure_symlink "$skills_dest/$skill_name" "$HUB_DIR/$skill_name" "$skill_dir" || true
    done
}

# 1. Universal hub (~/.agents/skills): read natively by Codex and Kimi CLI.
if ! ensure_symlink "$HUB_DIR" "$SKILLS_SRC" "$SKILLS_SRC"; then
    exit 1
fi

# 2. Harnesses wired with per-skill symlinks (preserves harness-managed state
#    such as ~/.claude/skills/synced/ and ~/.gemini/config/plugins/).
sync_per_skill_dir "$HOME_REAL/.gemini" "$HOME_REAL/.gemini/config/skills" || true
sync_per_skill_dir "$HOME_REAL/.claude" "$HOME_REAL/.claude/skills" || true
sync_per_skill_dir "$HOME_REAL/.pi/agent" "$HOME_REAL/.pi/agent/skills" || true
sync_per_skill_dir "$HOME_REAL/.copilot" "$HOME_REAL/.copilot/skills" || true

# 3. Warn (read-only) about legacy copies that would duplicate shared skills.
for skill_dir in "$SKILLS_SRC"/*; do
    [ -d "$skill_dir" ] && [ -f "$skill_dir/SKILL.md" ] || continue
    skill_name=$(basename -- "$skill_dir")
    for legacy_dir in "$HOME_REAL/.codex/skills" "$HOME_REAL/.gemini/antigravity-cli/skills"; do
        legacy_path="$legacy_dir/$skill_name"
        if [ -e "$legacy_path" ] || [ -L "$legacy_path" ]; then
            echo "note: duplicate skill at $legacy_path (already provided via $HUB_DIR)" >&2
        fi
    done
done

exit "$errors"
