#!/bin/sh
set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
SKILLS_SRC="$REPO_ROOT/agents/skills"
GEMINI_MANIFEST_SRC="$REPO_ROOT/agents/gemini-skills.json"
HUB_DIR="$HOME/.agents/skills"

if [ ! -d "$SKILLS_SRC" ]; then
    echo "error: missing shared skills directory: $SKILLS_SRC" >&2
    exit 1
fi

errors=0

rel_target() {
    link_dir=$1
    target_path=$2
    realpath -s --relative-to="$link_dir" "$target_path" 2>/dev/null || printf '%s\n' "$target_path"
}

ensure_symlink() {
    link_path=$1
    logical_target=$2
    expected_real=$3
    link_dir=$(dirname -- "$link_path")
    desired_target=$(rel_target "$link_dir" "$logical_target")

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

    mkdir -p "$link_dir"
    ln -s "$desired_target" "$link_path"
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
        "$HUB_DIR"/*|"$SKILLS_SRC"/*) return 0 ;;
    esac
    case "$real_resolved" in
        "$HUB_DIR"/*|"$SKILLS_SRC"/*) return 0 ;;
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

    mkdir -p "$skills_dest"

    # Prune stale symlinks that previously pointed into the shared skills store.
    for entry in "$skills_dest"/*; do
        [ -L "$entry" ] || continue
        raw_target=$(readlink -- "$entry")
        if is_managed_target "$skills_dest" "$raw_target" && [ ! -f "$entry/SKILL.md" ]; then
            rm -- "$entry"
            echo "pruned: $entry"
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

# 2. Antigravity global manifest (~/.gemini/config/skills.json).
if [ -d "$HOME/.gemini" ]; then
    ensure_symlink "$HOME/.gemini/config/skills.json" "$GEMINI_MANIFEST_SRC" "$GEMINI_MANIFEST_SRC" || true
else
    echo "skipped: $HOME/.gemini not present"
fi

# 3. Harnesses that need per-skill symlinks (preserves managed entries like
#    ~/.claude/skills/synced/).
sync_per_skill_dir "$HOME/.claude" "$HOME/.claude/skills" || true
sync_per_skill_dir "$HOME/.pi/agent" "$HOME/.pi/agent/skills" || true
sync_per_skill_dir "$HOME/.copilot" "$HOME/.copilot/skills" || true

# 4. Warn (read-only) about legacy copies that would duplicate shared skills.
for skill_dir in "$SKILLS_SRC"/*; do
    [ -d "$skill_dir" ] && [ -f "$skill_dir/SKILL.md" ] || continue
    skill_name=$(basename -- "$skill_dir")
    for legacy_dir in "$HOME/.codex/skills" "$HOME/.gemini/antigravity-cli/skills"; do
        legacy_path="$legacy_dir/$skill_name"
        if [ -e "$legacy_path" ] || [ -L "$legacy_path" ]; then
            echo "note: duplicate skill at $legacy_path (already provided via $HUB_DIR)" >&2
        fi
    done
done

exit "$errors"
