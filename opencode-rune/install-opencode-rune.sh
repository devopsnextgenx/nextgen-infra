#!/usr/bin/env bash
#
# install-opencode-rune.sh - installer/updater for OpenCode (Rune)
#
# Installs/updates, system-wide and for the current user:
#   * /opt/opencode/opencode-desktop-linux-x86_64.AppImage  (latest GitHub release)
#   * /usr/local/bin/rune                                   (shell launcher)
#   * /usr/local/share/applications/rune.desktop            (menu entry)
#   * /usr/share/icons/...                                  (app icon)
#   * ~/.config/opencode/{agents,prompts,references,skills,opencode.json,AGENTS.md}
#     (deployed from ./artifacts next to this script)
#
# Usage:
#   install-opencode-rune.sh [options]
#
# Options:
#   -h, --help        show this help and exit
#   -v, --version     show version information and exit
#   --artifact        install only the artifacts into ~/.config/opencode
#                     (skip the app, launcher, desktop entry and icon)
#   --no-download     skip the AppImage download; reuse the /opt/opencode copy
#   --force           overwrite existing files/settings without asking
#   --dry-run         show what would be done without making changes
#   --verify          check that the installation is complete and valid
#   --uninstall       remove everything this script installed
#
# Requires: curl, sudo (or root) for system install. Optional: jq or python3,
# sha256sum. POSIX-compatible: runs under bash, sh and zsh.

set -eu

SCRIPT_VERSION="2.0.0"
SCRIPT_NAME="install-opencode-rune.sh"

REPO="anomalyco/opencode-rune"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"

INSTALL_DIR="/opt/opencode"
APP_NAME="opencode-desktop-linux-x86_64.AppImage"
APP_PATH="${INSTALL_DIR}/${APP_NAME}"
VERSION_FILE="${INSTALL_DIR}/.version"

LAUNCHER_PATH="/usr/local/bin/rune"
DESKTOP_DIR="/usr/local/share/applications"
DESKTOP_FILE="${DESKTOP_DIR}/rune.desktop"
ICON_ROOT="/usr/share/icons"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARTIFACTS_SRC="${SCRIPT_DIR}/artifacts"
CONFIG_DIR="${HOME}/.config/opencode"
MANIFEST_FILE="${CONFIG_DIR}/.opencode-rune-manifest"

# --- flag / state -------------------------------------------------------------
FORCE=0; DRY_RUN=0; VERIFY=0; UNINSTALL=0; ARTIFACT_ONLY=0; DOWNLOAD=1
WORK_DIR=""; EXTRACT_ROOT=""; DOWNLOAD_PATH=""; BACKUP_DIRS=""; SUDO=""
tag=""; asset_url=""; digest=""

# --- colors (rule 13: colorized output, disabled when not a tty / NO_COLOR) ---
init_colors() {
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
        # The variables must contain real ESC bytes, not the literal text
        # "\033": the helpers print them with %s, which does not interpret
        # backslash escapes (only %b or the format string itself would).
        # Command substitution keeps this POSIX-compatible (no $'...').
        C_RED="$(printf '\033[0;31m')"; C_GRN="$(printf '\033[0;32m')"
        C_YEL="$(printf '\033[0;33m')"; C_BLU="$(printf '\033[0;34m')"
        C_BLD="$(printf '\033[1m')";    C_RST="$(printf '\033[0m')"
    else
        C_RED=''; C_GRN=''; C_YEL=''; C_BLU=''; C_BLD=''; C_RST=''
    fi
}

info() { printf '%s==>%s %s\n' "$C_BLU" "$C_RST" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$C_GRN" "$C_RST" "$*"; }
warn() { printf '%swarning:%s %s\n' "$C_YEL" "$C_RST" "$*" >&2; }
err()  { printf '%serror:%s %s\n' "$C_RED" "$C_RST" "$*" >&2; }
dry()  { printf '%s[dry-run]%s would: %s\n' "$C_YEL" "$C_RST" "$*"; }

# --- command wrappers honoring --dry-run (rule 7) -----------------------------
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "$*"
        return 0
    fi
    "$@"
}

# rule 12: elevated actions always go through sudo
run_sudo() {
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "$SUDO $*"
        return 0
    fi
    # shellcheck disable=SC2086
    $SUDO "$@"
}

# --- confirmation (rules 9 + 11: ask before destructive/overwriting actions) ---
confirm() {
    if [ "$FORCE" -eq 1 ] || [ "$DRY_RUN" -eq 1 ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        warn "confirmation required but stdin is not a terminal; use --force to override"
        return 1
    fi
    printf '%s [y/N] ' "$1"
    read -r _reply
    case "$_reply" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

setup_sudo() {
    if [ "$(id -u)" -eq 0 ]; then
        SUDO=""
    elif command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
    else
        err "root privileges required (run as root or install sudo)"
        exit 1
    fi
}

# --- help / version (rules 4 + 5) ----------------------------------------------
show_help() {
    cat <<EOF
${SCRIPT_NAME} ${SCRIPT_VERSION} - installer/updater for OpenCode (Rune)

Usage: ${SCRIPT_NAME} [options]

Options:
  -h, --help        show this help and exit
  -v, --version     show version information and exit
  --artifact        install only the artifacts (agents, prompts, references,
                    skills, opencode.json, AGENTS.md) into ~/.config/opencode
  --no-download     skip the AppImage download; reuse the /opt/opencode copy
  --force           overwrite existing files/settings without asking
  --dry-run         show what would be done without making changes
  --verify          check that the installation is complete and valid
  --uninstall       remove everything this script installed

What a default run installs:
  * latest OpenCode-Rune linux-x64 AppImage -> ${APP_PATH}
  * rune shell launcher                     -> ${LAUNCHER_PATH}
  * desktop entry                           -> ${DESKTOP_FILE}
  * app icons                               -> ${ICON_ROOT}
  * artifacts                               -> ${CONFIG_DIR}

Requires: curl, sudo (or root). Optional: jq or python3, sha256sum.
EOF
}

_read_version() {
    cat "$VERSION_FILE" 2>/dev/null || echo "not installed"
}

show_version() {
    echo "${SCRIPT_NAME} ${SCRIPT_VERSION}"
    echo "OpenCode (Rune) installed: $(_read_version)"
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)     show_help; exit 0 ;;
            -v|--version)  show_version; exit 0 ;;
            --artifact)    ARTIFACT_ONLY=1 ;;
            --no-download) DOWNLOAD=0 ;;
            --force)       FORCE=1 ;;
            --dry-run)     DRY_RUN=1 ;;
            --verify)      VERIFY=1 ;;
            --uninstall)   UNINSTALL=1 ;;
            *) err "unknown option: $1 (see --help)"; exit 2 ;;
        esac
        shift
    done
}

# --- latest release resolution --------------------------------------------------
fetch_latest() {
    info "Fetching latest release info from GitHub"
    _json="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$API_URL")" \
        || { err "could not fetch ${API_URL}"; exit 1; }

    if command -v jq >/dev/null 2>&1; then
        tag="$(printf '%s' "$_json" | jq -r '.tag_name // empty')"
        asset_url="$(printf '%s' "$_json" | jq -r '.assets[] | select(.name | test("linux-x64\\.AppImage$")) | .browser_download_url' | head -n1)"
        digest="$(printf '%s' "$_json" | jq -r '.assets[] | select(.name | test("linux-x64\\.AppImage$")) | .digest // empty' | head -n1)"
        digest="${digest#sha256:}"
    elif command -v python3 >/dev/null 2>&1; then
        eval "$(printf '%s' "$_json" | python3 -c '
import json, sys, shlex
d = json.load(sys.stdin)
vals = {"tag": d.get("tag_name", ""), "asset_url": "", "digest": ""}
for a in d.get("assets", []):
    if a.get("name", "").endswith("linux-x64.AppImage"):
        vals["asset_url"] = a.get("browser_download_url", "")
        vals["digest"] = (a.get("digest") or "").removeprefix("sha256:")
        break
for k, v in vals.items():
    print(f"{k}={shlex.quote(v)}")
')"
    else
        err "jq or python3 is required to parse the GitHub API response"
        exit 1
    fi

    [ -n "$tag" ] && [ -n "$asset_url" ] \
        || { err "no linux-x64 AppImage asset found in the latest release"; exit 1; }
    ok "latest release: ${tag}"
}

# --- app download / install (rule 10: curl shows a progress bar) ----------------
download_appimage() {
    info "Downloading OpenCode-Rune ${tag} linux-x64 AppImage"
    DOWNLOAD_PATH="${WORK_DIR}/${APP_NAME}"
    curl -fL --progress-bar --retry 3 --retry-delay 2 -o "$DOWNLOAD_PATH" "$asset_url" \
        || { err "download failed: ${asset_url}"; exit 1; }
    [ -s "$DOWNLOAD_PATH" ] || { err "downloaded file is empty"; exit 1; }
    if [ -n "$digest" ] && command -v sha256sum >/dev/null 2>&1; then
        _got="$(sha256sum "$DOWNLOAD_PATH" | awk '{print $1}')"
        [ "$_got" = "$digest" ] \
            || { err "sha256 mismatch (expected ${digest}, got ${_got})"; exit 1; }
        ok "sha256 checksum verified"
    fi
}

install_appimage() {
    run_sudo mkdir -p "$INSTALL_DIR"
    run_sudo install -m 755 "$DOWNLOAD_PATH" "$APP_PATH"
    printf '%s\n' "$tag" > "${WORK_DIR}/.version"
    run_sudo install -m 644 "${WORK_DIR}/.version" "$VERSION_FILE"
    manifest_add "$APP_PATH"
    manifest_add "$VERSION_FILE"
    ok "installed ${APP_PATH} (${tag})"
}

extract_appimage() {
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "extract desktop entry and icon from ${APP_PATH}"
        return 0
    fi
    info "Extracting desktop entry and icon from the AppImage"
    _ext="${WORK_DIR}/extract"
    mkdir -p "$_ext"
    ( cd "$_ext" && "$APP_PATH" --appimage-extract >/dev/null 2>&1 ) \
        || { err "AppImage extraction failed"; exit 1; }
    EXTRACT_ROOT="${_ext}/squashfs-root"
}

# --- manifest (tracks everything installed, used by --uninstall) ----------------
manifest_add() {
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "record in manifest: $1"
        return 0
    fi
    mkdir -p "$(dirname "$MANIFEST_FILE")"
    if [ ! -f "$MANIFEST_FILE" ] || ! grep -Fxq "$1" "$MANIFEST_FILE"; then
        printf '%s\n' "$1" >> "$MANIFEST_FILE"
    fi
}

# --- icons -----------------------------------------------------------------------
install_icons() {
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "install app icons into ${ICON_ROOT}"
        return 0
    fi
    if [ -n "$EXTRACT_ROOT" ] && [ -d "${EXTRACT_ROOT}/usr/share/icons" ]; then
        run_sudo mkdir -p "$ICON_ROOT"
        run_sudo cp -a "${EXTRACT_ROOT}/usr/share/icons/." "${ICON_ROOT}/"
        _find_root="${EXTRACT_ROOT}/usr/share/icons"
        find "$_find_root" -type f | while IFS= read -r _f; do
            manifest_add "${ICON_ROOT}/${_f#"$_find_root"/}"
        done
        ok "icons installed under ${ICON_ROOT}"
    elif [ -f "${SCRIPT_DIR}/opencode-dev.png" ]; then
        run_sudo mkdir -p "${ICON_ROOT}/hicolor/512x512/apps"
        run_sudo install -m 644 "${SCRIPT_DIR}/opencode-dev.png" \
            "${ICON_ROOT}/hicolor/512x512/apps/opencode-dev.png"
        manifest_add "${ICON_ROOT}/hicolor/512x512/apps/opencode-dev.png"
        ok "fallback icon installed (opencode-dev.png)"
    else
        warn "no icons found in the AppImage; skipping icon install"
    fi
}

# --- desktop entry ----------------------------------------------------------------
write_default_desktop() {
    cat > "$1" <<'EOF'
[Desktop Entry]
Type=Application
Name=OpenCode (Rune)
Comment=OpenCode desktop UI
Exec=/usr/local/bin/rune %u
Icon=opencode-dev
Terminal=false
Categories=Development;
StartupWMClass=ai.opencode.desktop.dev
MimeType=x-scheme-handler/opencode;
EOF
}

install_desktop() {
    info "Installing desktop entry to ${DESKTOP_FILE}"
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "write desktop entry to ${DESKTOP_FILE}"
        manifest_add "$DESKTOP_FILE"
        return 0
    fi
    _tmp="${WORK_DIR}/rune.desktop"
    _src=""
    if [ -n "$EXTRACT_ROOT" ]; then
        _src="$(find "$EXTRACT_ROOT" -path '*/usr/share/applications/*.desktop' -type f 2>/dev/null | head -n1)"
    fi
    if [ -n "$_src" ]; then
        # keep the app's own Name/Icon/StartupWMClass, route Exec via the launcher
        sed -E 's|^Exec=.*|Exec=/usr/local/bin/rune %u|' "$_src" > "$_tmp"
    elif [ -f "${SCRIPT_DIR}/rune.desktop" ]; then
        cp "${SCRIPT_DIR}/rune.desktop" "$_tmp"
    else
        write_default_desktop "$_tmp"
    fi
    run_sudo mkdir -p "$DESKTOP_DIR"
    run_sudo install -m 644 "$_tmp" "$DESKTOP_FILE"
    manifest_add "$DESKTOP_FILE"
    ok "desktop entry installed"
}

# --- rune shell launcher -------------------------------------------------------------
write_launcher_script() {
    cat > "$1" <<'EOF'
#!/bin/sh
# rune - launcher for the OpenCode (Rune) desktop app (system-wide).
app=""
for candidate in \
    "/opt/opencode/opencode-desktop-linux-x86_64.AppImage" \
    "${HOME:-}/bin/opencode-desktop-linux-x86_64.AppImage" \
    "/usr/local/bin/opencode-desktop-linux-x86_64.AppImage" \
    "/usr/bin/opencode-desktop-linux-x86_64.AppImage"
do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        app="$candidate"
        break
    fi
done

if [ -z "$app" ]; then
    echo "rune: opencode-desktop AppImage not found; run install-opencode-rune.sh" >&2
    exit 1
fi

exec "$app" "$@"
EOF
}

install_launcher() {
    info "Installing rune launcher to ${LAUNCHER_PATH}"
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "write launcher script to ${LAUNCHER_PATH}"
        manifest_add "$LAUNCHER_PATH"
        return 0
    fi
    _tmp="${WORK_DIR}/rune-launcher"
    write_launcher_script "$_tmp"
    run_sudo install -m 755 "$_tmp" "$LAUNCHER_PATH"
    manifest_add "$LAUNCHER_PATH"
    ok "launcher installed (run: rune)"
}

# --- artifacts deployment ----------------------------------------------------------------
same_content() {
    if [ -d "$1" ] && [ -d "$2" ]; then
        diff -rq "$1" "$2" >/dev/null 2>&1
    elif [ -f "$1" ] && [ -f "$2" ]; then
        cmp -s "$1" "$2"
    else
        return 1
    fi
}

backup_item() {
    _dst="$1"
    _bak="${CONFIG_DIR}/.opencode-rune-backup-$(date +%Y%m%d%H%M%S)"
    if [ "$DRY_RUN" -eq 1 ]; then
        dry "backup ${_dst} to ${_bak}/"
        return 0
    fi
    mkdir -p "$_bak"
    mv "$_dst" "${_bak}/$(basename "$_dst")"
    BACKUP_DIRS="${BACKUP_DIRS} ${_bak}"
    info "backed up ${_dst} -> ${_bak}/"
}

deploy_item() {
    _src="$1"; _dst="$2"
    if [ -e "$_dst" ]; then
        if same_content "$_src" "$_dst"; then
            ok "up to date: ${_dst}"
            manifest_add "$_dst"
            return 0
        fi
        if ! confirm "Overwrite existing ${_dst}?"; then
            warn "skipped (kept existing): ${_dst}"
            return 0
        fi
        backup_item "$_dst"
    fi
    if [ -d "$_src" ]; then
        run mkdir -p "$_dst"
        run cp -a "${_src}/." "${_dst}/"
    else
        run cp -a "$_src" "$_dst"
    fi
    manifest_add "$_dst"
    ok "installed: ${_dst}"
}

install_artifacts() {
    [ -d "$ARTIFACTS_SRC" ] || { err "artifacts directory not found: ${ARTIFACTS_SRC}"; exit 1; }
    info "Deploying artifacts to ${CONFIG_DIR}"
    run mkdir -p "$CONFIG_DIR"
    for _src in "$ARTIFACTS_SRC"/*; do
        [ -e "$_src" ] || continue
        deploy_item "$_src" "${CONFIG_DIR}/$(basename "$_src")"
    done
}

# --- cache refresh ------------------------------------------------------------------------
refresh_caches() {
    if command -v update-desktop-database >/dev/null 2>&1; then
        run_sudo update-desktop-database "$DESKTOP_DIR" 2>/dev/null || true
    fi
    if command -v gtk-update-icon-cache >/dev/null 2>&1 && [ -d "${ICON_ROOT}/hicolor" ]; then
        run_sudo gtk-update-icon-cache -f -t "${ICON_ROOT}/hicolor" 2>/dev/null || true
    fi
}

# --- uninstall (rule 6) ----------------------------------------------------------------------
remove_path() {
    _p="$1"
    case "$_p" in
        "$INSTALL_DIR"|"$INSTALL_DIR"/*|"$LAUNCHER_PATH"|"$DESKTOP_FILE"|"$ICON_ROOT"|"$ICON_ROOT"/*)
            [ -e "$_p" ] || return 0
            run_sudo rm -rf "$_p" ;;
        "$CONFIG_DIR"|"$CONFIG_DIR"/*)
            [ -e "$_p" ] || return 0
            run rm -rf "$_p" ;;
        *)
            warn "refusing to remove unexpected path: ${_p}"
            return 0 ;;
    esac
    ok "removed: ${_p}"
}

uninstall() {
    info "Uninstalling OpenCode (Rune)"
    setup_sudo
    if [ ! -f "$MANIFEST_FILE" ] && [ ! -e "$APP_PATH" ] && [ ! -e "$LAUNCHER_PATH" ]; then
        ok "nothing installed; nothing to do"
        return 0
    fi
    if ! confirm "Remove OpenCode (Rune) app, launcher, desktop entry, icons and artifacts?"; then
        warn "uninstall aborted"
        exit 0
    fi
    if [ -f "$MANIFEST_FILE" ]; then
        while IFS= read -r _p; do
            [ -n "$_p" ] || continue
            remove_path "$_p"
        done < "$MANIFEST_FILE"
        run rm -f "$MANIFEST_FILE"
    fi
    # known default locations (also covers installs made before manifest tracking)
    remove_path "$APP_PATH"
    remove_path "$VERSION_FILE"
    remove_path "$LAUNCHER_PATH"
    remove_path "$DESKTOP_FILE"
    if [ -d "$INSTALL_DIR" ]; then
        run_sudo rm -rf "$INSTALL_DIR"
    fi
    refresh_caches
    ok "uninstall complete"
    info "any earlier backups remain under ${CONFIG_DIR}/.opencode-rune-backup-*"
}

# --- verify (rule 8) ------------------------------------------------------------------------------
verify_artifacts() {
    _rc=0
    if [ ! -d "$ARTIFACTS_SRC" ]; then
        warn "artifacts source not found: ${ARTIFACTS_SRC}; skipping artifact check"
        return 0
    fi
    for _src in "$ARTIFACTS_SRC"/*; do
        [ -e "$_src" ] || continue
        _name="$(basename "$_src")"
        _dst="${CONFIG_DIR}/${_name}"
        if [ ! -e "$_dst" ]; then
            err "artifact missing: ${_dst}"; _rc=1
        elif ! same_content "$_src" "$_dst"; then
            warn "artifact differs from source: ${_dst}"
        else
            ok "artifact ok: ${_dst}"
        fi
    done
    if command -v jq >/dev/null 2>&1 && [ -f "${CONFIG_DIR}/opencode.json" ]; then
        if jq -e . "${CONFIG_DIR}/opencode.json" >/dev/null 2>&1; then
            ok "opencode.json is valid JSON"
        else
            err "opencode.json is not valid JSON"; _rc=1
        fi
    fi
    return $_rc
}

verify() {
    info "Verifying OpenCode (Rune) installation"
    _fail=0

    if [ -x "$APP_PATH" ]; then
        ok "app: ${APP_PATH} ($(_read_version))"
    else
        err "app missing or not executable: ${APP_PATH}"; _fail=1
    fi

    if [ -x "$LAUNCHER_PATH" ] && sh -n "$LAUNCHER_PATH" 2>/dev/null; then
        ok "launcher: ${LAUNCHER_PATH}"
    else
        err "launcher missing or invalid: ${LAUNCHER_PATH}"; _fail=1
    fi

    if [ -f "$DESKTOP_FILE" ] && grep -q '^Exec=' "$DESKTOP_FILE"; then
        ok "desktop entry: ${DESKTOP_FILE}"
    else
        err "desktop entry missing or invalid: ${DESKTOP_FILE}"; _fail=1
    fi

    if find "${ICON_ROOT}/hicolor" \( -name 'opencode-rune*' -o -name 'opencode-dev*' \) -type f 2>/dev/null | head -n1 | grep -q .; then
        ok "icon installed under ${ICON_ROOT}"
    else
        err "icon not found under ${ICON_ROOT}"; _fail=1
    fi

    verify_artifacts || _fail=1

    if [ "$_fail" -eq 0 ]; then
        ok "verification passed"
    else
        err "verification failed"
        return 1
    fi
}

# --- summary ------------------------------------------------------------------------------
summary() {
    printf '\n%sOpenCode (Rune) install summary:%s\n' "$C_BLD" "$C_RST"
    echo "   app:       ${APP_PATH} ($(_read_version))"
    echo "   launcher:  ${LAUNCHER_PATH}  (run: rune)"
    echo "   desktop:   ${DESKTOP_FILE}"
    echo "   icons:     ${ICON_ROOT}"
    echo "   artifacts: ${CONFIG_DIR} (agents, prompts, references, skills, opencode.json, AGENTS.md)"
}

# --- main -----------------------------------------------------------------------------------
main() {
    init_colors
    parse_args "$@"

    if [ "$VERIFY" -eq 1 ]; then
        verify
        exit 0
    fi
    if [ "$UNINSTALL" -eq 1 ]; then
        uninstall
        exit 0
    fi

    setup_sudo
    WORK_DIR="$(mktemp -d /tmp/opencode-rune-install.XXXXXX)"
    trap 'rm -rf "$WORK_DIR"' EXIT

    if [ "$ARTIFACT_ONLY" -eq 1 ]; then
        install_artifacts
        printf '\n%sArtifacts deployed to %s%s\n' "$C_BLD" "$CONFIG_DIR" "$C_RST"
        exit 0
    fi

    if [ "$DOWNLOAD" -eq 1 ]; then
        fetch_latest
        _need=1
        if [ "$FORCE" -eq 0 ] && [ "$DRY_RUN" -eq 0 ] && [ -x "$APP_PATH" ] \
           && [ "$(cat "$VERSION_FILE" 2>/dev/null || true)" = "$tag" ]; then
            _need=0
            info "OpenCode (Rune) ${tag} is already installed (use --force to reinstall)"
        fi
        if [ "$DRY_RUN" -eq 1 ]; then
            dry "download OpenCode-Rune ${tag} linux-x64 AppImage -> ${APP_PATH}"
            dry "install to ${APP_PATH} and record version ${tag}"
        elif [ "$_need" -eq 1 ]; then
            download_appimage
            install_appimage
        fi
    fi

    if [ "$DRY_RUN" -eq 0 ] && [ ! -x "$APP_PATH" ]; then
        err "${APP_PATH} is missing; run without --no-download"
        exit 1
    fi

    extract_appimage
    install_icons
    install_desktop
    install_launcher
    install_artifacts
    refresh_caches
    summary
}

main "$@"