#!/usr/bin/env bash
#
# boot-update-extensions.sh
# -------------------------
# Keeps personally-forked WebExtensions up-to-date on every Plasma/desktop
# startup, and stages them into a single unpacked folder you can load from
# manually (chrome://extensions > Load unpacked, or --load-extension).
#
# Why this exists
# ---------------
# Chromium (Chrome/Brave/Edge) and Firefox only auto-update extensions
# installed from their official stores. A fork loaded unpacked never updates
# itself, so on every boot this script:
#   1. fast-forwards each local extension repo from its upstream (and your
#      own fork), and
#   2. syncs the extension source into a staging folder ready for manual load.
#
# Git workflow (one-time setup, per extension)
# --------------------------------------------
#   # plasma-browser-integration
#   git -C <repo> remote set-url origin https://github.com/<YOU>/plasma-browser-integration.git
#   git -C <repo> push -u origin master
#
#   # LocalCDN
#   git -C <repo> remote set-url origin https://codeberg.org/<YOU>/LocalCDN.git
#   git -C <repo> push -u origin main
#
# Install
# -------
#   cp boot-update-extensions.sh ~/.local/bin/plasma-browser-extensions-boot
#   chmod +x ~/.local/bin/plasma-browser-extensions-boot
#   # Point at your repo clones (adjust paths):
#   echo 'export PLASMA_BROWSER_INTEGRATION_DIR="$HOME/.../plasma-browser-integration"' >> ~/.profile
#   echo 'export LOCALCDN_DIR="$HOME/.../LocalCDN"'               >> ~/.profile
#   # Plasma: System Settings > Startup and Shutdown > Autostart > add
#   # ~/.local/bin/plasma-browser-extensions-boot
#   # (or copy plasma-browser-extensions-boot.desktop to ~/.config/autostart/)
#
set -uo pipefail

# ---------------------------------------------------------------------------
# Extension registry
# Each extension is registered with register_extension <name> <repo_dir> \
#     <src_dir> <git_url> <chrome_id> <gecko_id> <manifest_v2> <browsers>
#   chrome_id  : stable unpacked extension ID (from manifest "key").
#   gecko_id   : Firefox extension ID.
#   manifest_v2: "true" for V2, "false" for V3.
#   browsers   : space-separated list of {chrome,brave,chromium,edge,firefox}.
# ---------------------------------------------------------------------------
EXT_NAMES=()
EXT_REPO_DIRS=()
EXT_SRC_DIRS=()
EXT_GIT_URLS=()
EXT_CHROME_IDS=()
EXT_GECKO_IDS=()
EXT_MANIFEST_V2=()
EXT_BROWSERS=()

register_extension() {
    EXT_NAMES+=("$1")
    EXT_REPO_DIRS+=("$2")
    EXT_SRC_DIRS+=("$3")
    EXT_GIT_URLS+=("$4")
    EXT_CHROME_IDS+=("$5")
    EXT_GECKO_IDS+=("$6")
    EXT_MANIFEST_V2+=("$7")
    EXT_BROWSERS+=("$8")
}

# --- plasma-browser-integration (KDE desktop integration, Manifest V3) ---
register_extension \
    "plasma-browser-integration" \
    "${PLASMA_BROWSER_INTEGRATION_DIR:-}" \
    "extension" \
    "https://github.com/DanGLVK/plasma-browser-integration.git" \
    "fbdleeelanffhiekdffcdfaahimpcken" \
    "plasma-browser-integration@kde.org" \
    "false" \
    "chrome brave chromium edge firefox"

# --- LocalCDN (CDN emulation / privacy, Manifest V2, codeberg) ---
#   LocalCDN's manifest was given a local RSA key so it gets a stable
#   Chromium extension ID: mnapdapjolfbfbgkmdoifjbblgpiabcd
register_extension \
    "LocalCDN" \
    "${LOCALCDN_DIR:-}" \
    "." \
    "https://codeberg.org/nobody/LocalCDN.git" \
    "mnapdapjolfbfbgkmdoifjbblgpiabcd" \
    "{b86e4813-687a-43e6-ab65-0bde4ab75758}" \
    "true" \
    "firefox chrome brave chromium edge"

# ---------------------------------------------------------------------------
# Configuration / paths
# ---------------------------------------------------------------------------
LOG_DIR="${PLASMA_EXT_UPDATE_LOG_DIR:-$HOME/.local/share/plasma-browser-extensions}"
LOG_FILE="$LOG_DIR/boot-update.log"
STAGE_DIR="${PLASMA_EXT_STAGE_DIR:-$HOME/.local/share/plasma-browser-extensions/stage}"
mkdir -p "$LOG_DIR" "$STAGE_DIR"

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*"   | tee -a "$LOG_FILE"; }
err()  { printf '[%s] ERROR: %s\n' "$(date '+%F %T')" "$*" >&2 | tee -a "$LOG_FILE"; }

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Resolve the repo directory for an extension index.
# Bash variable names cannot contain hyphens, so convert them to underscores
# (plasma-browser-integration -> PLASMA_BROWSER_INTEGRATION_DIR).
resolve_repo_dir() {
    local idx="$1" name="$2"
    local env_var
    env_var="$(printf '%s' "${name^^}" | tr '-' '_')_DIR"
    local dir="${EXT_REPO_DIRS[$idx]}"
    if [[ -n "$dir" && -f "$dir/$(manifest_path "$idx")" ]]; then
        echo "$dir"
        return 0
    fi
    if [[ -n "${!env_var:-}" && -f "${!env_var}/$(manifest_path "$idx")" ]]; then
        echo "${!env_var}"
        return 0
    fi
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$script_dir/$(manifest_path "$idx")" ]]; then
        echo "$script_dir"
        return 0
    fi
    local cand
    for cand in \
        "$HOME/$name" \
        "$HOME/Documentos/checksum/re/$name" \
        "$HOME/git/$name" \
        "$HOME/src/$name" \
    ; do
        if [[ -f "$cand/$(manifest_path "$idx")" ]]; then
            echo "$cand"
            return 0
        fi
    done
    return 1
}

manifest_path() {
    local idx="$1"
    echo "${EXT_SRC_DIRS[$idx]}/manifest.json"
}

# ---------------------------------------------------------------------------
# 1. Update each extension source from git (fast-forward only)
# ---------------------------------------------------------------------------
update_extension() {
    local idx="$1" name="$2"
    local repo_dir src_dir git_url manifest env_var
    env_var="$(printf '%s' "${name^^}" | tr '-' '_')_DIR"
    repo_dir="$(resolve_repo_dir "$idx" "$name")" || {
        err "Cannot locate $name repo clone. Set $env_var to its path."
        return 1
    }
    EXT_REPO_DIRS[$idx]="$repo_dir"
    src_dir="${EXT_SRC_DIRS[$idx]}"
    git_url="${EXT_GIT_URLS[$idx]}"
    manifest="$repo_dir/$(manifest_path "$idx")"

    cd "$repo_dir" || return 1

    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        err "Not a git repository: $repo_dir"
        return 1
    fi

    # Ensure the upstream remote points at the canonical project.
    git remote get-url upstream >/dev/null 2>&1 \
        && git remote set-url upstream "$git_url" >/dev/null 2>&1 \
        || git remote add upstream "$git_url" >/dev/null 2>&1

    local current_branch
    current_branch="$(git rev-parse --abbrev-ref HEAD)"

    log "[$name] Fetching updates from upstream ($git_url)…"
    if ! git fetch --tags --quiet upstream 2>>"$LOG_FILE"; then
        log "[$name] Upstream fetch failed; trying origin…"
        git fetch --tags --quiet origin 2>>"$LOG_FILE" || true
    fi

    local remote_branch=""
    if git rev-parse --verify --quiet "refs/remotes/upstream/$current_branch" >/dev/null 2>&1; then
        remote_branch="upstream/$current_branch"
    elif git rev-parse --verify --quiet "refs/remotes/origin/$current_branch" >/dev/null 2>&1; then
        remote_branch="origin/$current_branch"
    fi

    if [[ -z "$remote_branch" ]]; then
        log "[$name] No remote branch for '$current_branch'; skipping merge."
    elif git merge-base --is-ancestor HEAD "$remote_branch" 2>/dev/null; then
        log "[$name] Already up to date ($current_branch <= $remote_branch)."
    elif git merge-base --is-ancestor "$remote_branch" HEAD 2>/dev/null; then
        log "[$name] Local branch is ahead of $remote_branch; nothing to pull."
    else
        if git merge --ff-only "$remote_branch" 2>>"$LOG_FILE"; then
            log "[$name] Updated (fast-forwarded to $remote_branch)."
        else
            err "[$name] Not a fast-forward. Merge manually: git -C $repo_dir merge $remote_branch"
            return 1
        fi
    fi

    if [[ ! -f "$manifest" ]]; then
        err "[$name] manifest.json missing after update ($manifest)."
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# 2. Sync the extension into the staging folder (for manual load)
# ---------------------------------------------------------------------------
stage_extension() {
    local idx="$1" name="$2"
    local repo_dir="${EXT_REPO_DIRS[$idx]}"
    local src_rel="${EXT_SRC_DIRS[$idx]}"
    local src_dir="$repo_dir/$src_rel"
    local dest="$STAGE_DIR/$name"

    if [[ ! -d "$src_dir" ]]; then
        err "[$name] Source directory not found: $src_dir"
        return 1
    fi

    # rsync keeps the destination an exact mirror of the source (deletes stale files).
    if have_cmd rsync; then
        rsync -a --delete "$src_dir/" "$dest/" 2>>"$LOG_FILE"
    else
        # Fallback: cp -r (does not delete stale files, but is acceptable)
        rm -rf "$dest"
        cp -r "$src_dir" "$dest"
    fi

    log "[$name] Staged to: $dest"
    echo "$dest"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    log "================ boot update extensions ================"

    local count="${#EXT_NAMES[@]}"
    local i
    for (( i=0; i<count; i++ )); do
        local name="${EXT_NAMES[$i]}"
        if ! update_extension "$i" "$name"; then
            err "[$name] update failed; continuing with existing code."
        fi
    done

    echo ""
    log "Staging unpacked extensions for manual load:"
    echo ""

    for (( i=0; i<count; i++ )); do
        local name="${EXT_NAMES[$i]}"
        local chrome_id="${EXT_CHROME_IDS[$i]}"
        local gecko_id="${EXT_GECKO_IDS[$i]}"
        local is_v2="${EXT_MANIFEST_V2[$i]}"
        local dest
        dest="$(stage_extension "$i" "$name")" || continue

        echo "  $name"
        echo "    Folder:    $dest"
        if [[ -n "$chrome_id" ]]; then
            echo "    Chrome ID: $chrome_id"
        else
            echo "    Chrome ID: assigned on load (no manifest key)"
        fi
        if [[ -n "$gecko_id" ]]; then
            echo "    Firefox ID: $gecko_id"
        fi
        if [[ "$is_v2" == "true" ]]; then
            echo "    Note:      Manifest V2 — Chrome >=108 blocks V2; Brave may still work"
        fi
        echo ""
    done

    echo "  Load any of these folders with:"
    echo "    google-chrome-stable --load-extension=<folder>"
    echo "    brave-origin-nightly --load-extension=<folder>"
    echo "  Or in the browser: chrome://extensions > Developer mode > Load unpacked"
    echo ""
    log "================== boot update complete =================="
}

main "$@"
