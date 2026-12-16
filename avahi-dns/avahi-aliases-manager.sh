#!/bin/bash
# avahi-aliases-manager.sh
#
# Interactive, idempotent manager for mDNS aliases published with avahi.
# Aliases are built as  <subdomain>-<hostname>.local  and all of them point
# at this machine's primary IPv4 address, published by ONE systemd service.
#
# State (kept between runs, never overwritten unless you change it):
#   /etc/avahi/aliases.conf   -> HOST_NAME="<hostname>"
#   /etc/avahi/aliases.list   -> one SUBDOMAIN per line (without host/.local)

set -uo pipefail

PROG=$(basename "$0")
BIN=/usr/local/bin/avahi-aliases.sh
CONF=/etc/avahi/aliases.conf
LIST=/etc/avahi/aliases.list
UNIT=/etc/systemd/system/avahi-aliases.service
HOSTS=/etc/avahi/hosts
SERVICE=avahi-aliases.service

HOST_NAME=""

# ---- colors -----------------------------------------------------------
if [ -t 1 ]; then
  RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BLUE=$'\e[34m'
  MAGENTA=$'\e[35m'; CYAN=$'\e[36m'; BOLD=$'\e[1m'; DIM=$'\e[2m'; RST=$'\e[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; MAGENTA=""; CYAN=""; BOLD=""; DIM=""; RST=""
fi

info()  { printf '%s\n' "${CYAN}ℹ${RST} $*"; }
ok()    { printf '%s\n' "${GREEN}✔${RST} $*"; }
warn()  { printf '%s\n' "${YELLOW}⚠${RST} $*"; }
err()   { printf '%s\n' "${RED}✘${RST} $*" >&2; }
title() { printf '%s\n' "${BOLD}${MAGENTA}$*${RST}"; }

cleanup() { tput cnorm 2>/dev/null || true; }
trap cleanup EXIT
trap 'cleanup; echo; exit 130' INT

usage() {
  cat <<EOF
${BOLD}Usage:${RST} sudo $PROG [-h|--help]

Interactive manager for mDNS aliases (avahi). Aliases are named
<subdomain>-<hostname>.local and published by one systemd service
(avahi-aliases.service). Run it again at any time: existing names are kept,
you only add, edit or remove what you choose.

Menu keys:  ↑/↓ (or k/j) move, Enter select, Space toggle (multi-select),
            a toggle all, q cancel / back.

Files:
  $CONF   host name used as suffix
  $LIST   subdomains, one per line
  $BIN    runtime script run by systemd
  $UNIT
EOF
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac

# ---- need root --------------------------------------------------------
if [ "$EUID" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

# ---- validation / helpers --------------------------------------------
valid_label() { [[ $1 =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; }

# turn user input into a bare subdomain:
#  "Pixtor-ZBOX.local" -> "pixtor"   (lowercase, strip .local and -<host>)
normalize_sub() {
  local s=${1,,}
  s=${s// /}
  s=${s%.local}
  [ -n "$HOST_NAME" ] && s=${s%-"$HOST_NAME"}
  printf '%s' "$s"
}

full_name() { printf '%s-%s.local' "$1" "$HOST_NAME"; }

load_conf() {
  HOST_NAME=""
  # shellcheck disable=SC1090
  [ -r "$CONF" ] && . "$CONF"
  HOST_NAME=${HOST_NAME:-}
}

save_conf() {
  mkdir -p "$(dirname "$CONF")"
  printf 'HOST_NAME=%q\n' "$HOST_NAME" > "$CONF"
}

read_list() {
  SUBS=()
  [ -f "$LIST" ] || return 0
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line//[$'\t\r ']/}
    [[ -z "$line" || "$line" == \#* ]] && continue
    SUBS+=("$line")
  done < "$LIST"
}

write_list() { # args: subdomains...
  mkdir -p "$(dirname "$LIST")"
  : > "$LIST"
  local s
  for s in "$@"; do printf '%s\n' "$s" >> "$LIST"; done
}

in_list() { # $1 = subdomain
  local s
  for s in "${SUBS[@]:-}"; do [ "$s" = "$1" ] && return 0; done
  return 1
}

pause() { echo; read -rsp "${DIM}Press Enter to continue…${RST}" _; echo; }

confirm() { # $1 = prompt ; default No
  local a
  read -rp "$1 ${DIM}[y/N]${RST} " a
  [[ ${a,,} == y || ${a,,} == yes ]]
}

service_installed() { [ -f "$UNIT" ] && [ -x "$BIN" ]; }
service_active()    { systemctl is-active --quiet "$SERVICE" 2>/dev/null; }

# ---- arrow-key / space menu -------------------------------------------
# choose <single|multi> "<title>" item...
#   single -> sets CHOICE   (index)
#   multi  -> sets CHOICES  (array of indices)
# returns 1 when cancelled (q / Esc) or when there is nothing to choose.
CHOICE=-1
CHOICES=()
choose() {
  local mode=$1 ttl=$2; shift 2
  local items=("$@") n=$# cur=0 i key k2 first=1 hint ptr box label
  local -a sel=()
  CHOICE=-1; CHOICES=()
  [ "$n" -gt 0 ] || return 1
  for ((i = 0; i < n; i++)); do sel[i]=0; done

  if [ "$mode" = multi ]; then
    hint="↑/↓ move · space select · a toggle all · enter confirm · q cancel"
  else
    hint="↑/↓ move · enter select · q back"
  fi
  printf '%s\n%s\n' "${BOLD}${CYAN}${ttl}${RST}" "${DIM}${hint}${RST}"
  tput civis 2>/dev/null

  while true; do
    (( first )) || printf '\e[%dA' "$n"
    first=0
    for ((i = 0; i < n; i++)); do
      ptr="  "; box=""; label=${items[i]}
      if [ "$i" -eq "$cur" ]; then ptr="${CYAN}❯${RST} "; label="${BOLD}${label}${RST}"; fi
      if [ "$mode" = multi ]; then
        if [ "${sel[i]}" -eq 1 ]; then box="${GREEN}[x]${RST} "; else box="${DIM}[ ]${RST} "; fi
      fi
      printf '\e[2K%s%s%s\n' "$ptr" "$box" "$label"
    done

    IFS= read -rsn1 key || { cleanup; return 1; }
    case "$key" in
      $'\e')
        k2=""
        read -rsn2 -t 0.05 k2 || true
        case "$k2" in
          '[A') cur=$(( (cur - 1 + n) % n )) ;;
          '[B') cur=$(( (cur + 1) % n )) ;;
          '')   cleanup; return 1 ;;   # bare Esc
        esac ;;
      k) cur=$(( (cur - 1 + n) % n )) ;;
      j) cur=$(( (cur + 1) % n )) ;;
      ' ')
        if [ "$mode" = multi ]; then sel[cur]=$(( 1 - sel[cur] )); fi ;;
      a|A)
        if [ "$mode" = multi ]; then
          local all=1
          for ((i = 0; i < n; i++)); do [ "${sel[i]}" -eq 0 ] && all=0; done
          for ((i = 0; i < n; i++)); do sel[i]=$(( 1 - all )); done
        fi ;;
      '') break ;;                     # Enter
      q|Q) cleanup; return 1 ;;
    esac
  done
  cleanup

  if [ "$mode" = multi ]; then
    for ((i = 0; i < n; i++)); do [ "${sel[i]}" -eq 1 ] && CHOICES+=("$i"); done
  else
    CHOICE=$cur
  fi
  return 0
}

# ---- host name ---------------------------------------------------------
ask_host_name() {
  local default current=${HOST_NAME:-} input
  default=${current:-$(hostname -s 2>/dev/null | tr '[:upper:]' '[:lower:]')}
  while true; do
    read -rep "${BOLD}Host name${RST} (used as suffix: subdomain-${CYAN}<hostname>${RST}.local): " -i "$default" input
    input=${input,,}; input=${input%.local}; input=${input// /}
    if [ -z "$input" ]; then err "Host name cannot be empty."; continue; fi
    if ! valid_label "$input"; then
      err "Use only a-z, 0-9 and '-' (no leading/trailing '-'), max 63 chars."; continue
    fi
    HOST_NAME=$input
    save_conf
    ok "Host name set to ${BOLD}${HOST_NAME}${RST}  (aliases look like ${CYAN}name-${HOST_NAME}.local${RST})"
    return 0
  done
}

ensure_host_name() {
  load_conf
  if [ -z "$HOST_NAME" ]; then
    title "First-time setup"
    ask_host_name
    echo
  fi
}

# ---- runtime script + unit -------------------------------------------
write_runtime_script() {
  cat > "$BIN" <<'EOF_RUNTIME'
#!/bin/bash
# avahi-aliases.sh - publish mDNS aliases for this host (run by systemd)
# Names are built as <subdomain>-<HOST_NAME>.local from:
#   /etc/avahi/aliases.conf  (HOST_NAME=...)
#   /etc/avahi/aliases.list  (one subdomain per line)

CONF=/etc/avahi/aliases.conf
LIST=${1:-/etc/avahi/aliases.list}

case "${1:-}" in
  -h|--help)
    echo "Usage: avahi-aliases.sh [LIST_FILE]"
    echo "Publishes <subdomain>-<HOST_NAME>.local for every subdomain in LIST_FILE."
    exit 0 ;;
esac

[ -r "$CONF" ] || { echo "cannot read $CONF" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF"
[ -n "${HOST_NAME:-}" ] || { echo "HOST_NAME not set in $CONF" >&2; exit 1; }
[ -r "$LIST" ] || { echo "cannot read $LIST" >&2; exit 1; }

IP=""
for _ in $(seq 1 30); do
  IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')
  [ -n "$IP" ] && break
  sleep 1
done
[ -n "$IP" ] || { echo "no IPv4 address found" >&2; exit 1; }

trap 'kill $(jobs -p) 2>/dev/null' EXIT TERM INT

count=0
while read -r sub; do
  [[ -z "$sub" || "$sub" == \#* ]] && continue
  name="${sub}-${HOST_NAME}.local"
  avahi-publish -a -R "$name" "$IP" &
  count=$((count + 1))
done < "$LIST"

if [ "$count" -eq 0 ]; then
  echo "no aliases configured in $LIST; nothing to publish"
  exit 0
fi
echo "publishing $count aliases for $IP"
wait -n
EOF_RUNTIME
  chmod +x "$BIN"
}

write_unit() {
  cat > "$UNIT" <<EOF_UNIT
[Unit]
Description=Publish all mDNS aliases for this host
After=avahi-daemon.service network-online.target
Requires=avahi-daemon.service
Wants=network-online.target

[Service]
ExecStart=$BIN $LIST
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF_UNIT
}

# re-publish after any change to the list or host name
apply_changes() {
  if service_installed; then
    if systemctl restart "$SERVICE"; then
      ok "Service restarted, changes are live."
    else
      err "Could not restart $SERVICE (see: journalctl -u avahi-aliases)"
    fi
  else
    warn "Service is not installed yet. Choose ${BOLD}Install / update service${RST} from the menu."
  fi
}

# ---- actions -----------------------------------------------------------
action_install() {
  title "Install / update service"
  echo

  if ! command -v avahi-publish >/dev/null; then
    warn "avahi-publish not found."
    if command -v apt-get >/dev/null && confirm "Install avahi-daemon and avahi-utils with apt?"; then
      apt-get install -y avahi-daemon avahi-utils || { err "apt install failed"; return; }
    else
      err "Install it manually (Debian/Ubuntu: apt install avahi-utils) and retry."
      return
    fi
  fi

  [ -f "$LIST" ] || { : > "$LIST"; info "Created empty alias list at $LIST"; }
  read_list
  [ "${#SUBS[@]}" -eq 0 ] && warn "Alias list is empty. Add names with ${BOLD}Add domains${RST}."

  write_runtime_script
  write_unit
  ok "Wrote $BIN and $UNIT"

  systemctl restart avahi-daemon
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null 2>&1
  systemctl restart "$SERVICE"
  sleep 2
  echo
  systemctl --no-pager --lines=0 status "$SERVICE" || true
  echo
  ok "Publisher processes running: $(pgrep -c avahi-publish || true)"
  info "Existing names were kept. Use the menu to add, edit or delete."
}

action_list() {
  title "Configured domains  (host: ${HOST_NAME})"
  echo
  read_list
  if [ "${#SUBS[@]}" -eq 0 ]; then
    warn "No domains configured yet."
    return
  fi
  local s fn i=1 state
  for s in "${SUBS[@]}"; do
    fn=$(full_name "$s")
    if pgrep -f "avahi-publish -a -R $fn " >/dev/null 2>&1; then
      state="${GREEN}● published${RST}"
    else
      state="${DIM}○ not published${RST}"
    fi
    printf ' %s%2d.%s %-40s %s\n' "$DIM" "$i" "$RST" "${CYAN}${fn}${RST}" "$state"
    i=$((i + 1))
  done
  echo
  info "${#SUBS[@]} domain(s). Test resolution from ANOTHER device: ping <name>.local"
}

action_add() {
  title "Add domains"
  info "Enter subdomain(s) only; ${BOLD}-${HOST_NAME}.local${RST} is appended automatically."
  info "Separate several with spaces or commas. Empty line cancels."
  echo
  local input tok sub added=0
  read -rep "${BOLD}Subdomain(s):${RST} " input
  [ -z "${input// /}" ] && { warn "Cancelled."; return; }
  input=${input//,/ }

  read_list
  local max=$(( 63 - ${#HOST_NAME} - 1 ))
  local new=("${SUBS[@]:-}")
  [ -z "${new[0]:-}" ] && new=()

  for tok in $input; do
    sub=$(normalize_sub "$tok")
    if ! valid_label "$sub"; then
      err "'$tok' is not valid (use a-z, 0-9, '-')."; continue
    fi
    if [ "${#sub}" -gt "$max" ]; then
      err "'$sub' is too long (max $max chars with host '${HOST_NAME}')."; continue
    fi
    if in_list "$sub"; then
      warn "$(full_name "$sub") already exists, skipped."; continue
    fi
    new+=("$sub"); SUBS+=("$sub"); added=$((added + 1))
    ok "Added ${CYAN}$(full_name "$sub")${RST}"
  done

  if [ "$added" -gt 0 ]; then
    write_list "${new[@]}"
    apply_changes
  else
    info "Nothing added."
  fi
}

action_edit() {
  read_list
  if [ "${#SUBS[@]}" -eq 0 ]; then warn "No domains to edit."; return; fi
  local labels=() s
  for s in "${SUBS[@]}"; do labels+=("$(full_name "$s")"); done

  choose single "Edit domain: select one" "${labels[@]}" || { warn "Cancelled."; return; }
  local old=${SUBS[CHOICE]} input sub
  echo
  info "Editing ${CYAN}$(full_name "$old")${RST} (only the subdomain part is editable)"
  read -rep "${BOLD}New subdomain:${RST} " -i "$old" input
  sub=$(normalize_sub "$input")

  if [ -z "$sub" ] || [ "$sub" = "$old" ]; then info "No change."; return; fi
  if ! valid_label "$sub"; then err "'$input' is not valid."; return; fi
  if [ "${#sub}" -gt $(( 63 - ${#HOST_NAME} - 1 )) ]; then err "Name too long."; return; fi
  if in_list "$sub"; then err "$(full_name "$sub") already exists."; return; fi

  local out=() x
  for x in "${SUBS[@]}"; do
    if [ "$x" = "$old" ]; then out+=("$sub"); else out+=("$x"); fi
  done
  write_list "${out[@]}"
  ok "Renamed ${RED}$(full_name "$old")${RST} → ${GREEN}$(full_name "$sub")${RST}"
  apply_changes
}

action_delete() {
  read_list
  if [ "${#SUBS[@]}" -eq 0 ]; then warn "No domains to delete."; return; fi
  local labels=() s
  for s in "${SUBS[@]}"; do labels+=("$(full_name "$s")"); done

  choose multi "Delete domains: select one or more" "${labels[@]}" || { warn "Cancelled."; return; }
  if [ "${#CHOICES[@]}" -eq 0 ]; then warn "Nothing selected."; return; fi

  echo
  warn "About to remove:"
  local idx
  for idx in "${CHOICES[@]}"; do printf '   %s- %s%s\n' "$RED" "${labels[idx]}" "$RST"; done
  echo
  confirm "Delete ${#CHOICES[@]} domain(s)?" || { info "Cancelled."; return; }

  declare -A drop=()
  for idx in "${CHOICES[@]}"; do drop["${SUBS[idx]}"]=1; done
  local keep=()
  for s in "${SUBS[@]}"; do [ -z "${drop[$s]:-}" ] && keep+=("$s"); done
  write_list "${keep[@]:-}"
  [ "${#keep[@]}" -eq 0 ] && : > "$LIST"
  ok "Removed ${#CHOICES[@]} domain(s)."
  apply_changes
}

action_change_host() {
  title "Change host name"
  echo
  warn "Every alias will be renamed to <subdomain>-<new-host>.local."
  local old=$HOST_NAME
  ask_host_name
  if [ "$old" != "$HOST_NAME" ]; then apply_changes; else info "No change."; fi
}

action_clean_hosts() {
  title "Clean $HOSTS"
  echo
  info "Static entries for this machine's own names cause 'Local name collision'."
  [ -f "$HOSTS" ] || { warn "$HOSTS does not exist, nothing to do."; return; }
  read_list
  [ "${#SUBS[@]}" -gt 0 ] || { warn "No domains configured."; return; }

  local s fn esc removed=0
  cp -a "$HOSTS" "$HOSTS.bak"
  for s in "${SUBS[@]}"; do
    fn=$(full_name "$s"); esc=${fn//./\\.}
    if grep -Eq "^[^#].*[[:space:]]${esc}[[:space:]]*$" "$HOSTS"; then
      sed -i -E "/^[^#].*[[:space:]]${esc}[[:space:]]*$/d" "$HOSTS"
      removed=$((removed + 1))
      ok "Removed entry for $fn"
    fi
  done
  info "Removed $removed matching entries (backup: $HOSTS.bak)"
  [ "$removed" -gt 0 ] && systemctl restart avahi-daemon && apply_changes
}

action_status() {
  title "Service status"
  echo
  systemctl status "$SERVICE" --no-pager || true
  echo
  echo "Publisher processes: $(pgrep -c avahi-publish || true)"
  pgrep -a avahi-publish || true
}

action_uninstall() {
  title "Uninstall service"
  echo
  confirm "Stop and remove the service and runtime script? (list and host name are kept)" || {
    info "Cancelled."; return; }
  systemctl disable --now "$SERVICE" 2>/dev/null || true
  rm -f "$UNIT" "$BIN"
  systemctl daemon-reload
  systemctl reset-failed "$SERVICE" 2>/dev/null || true
  ok "Removed service and $BIN."
  info "Kept $LIST and $CONF (delete them manually for a full wipe)."
}

# ---- main menu ----------------------------------------------------------
header() {
  clear
  local svc cnt
  if service_installed; then
    if service_active; then svc="${GREEN}installed · running${RST}"; else svc="${YELLOW}installed · not running${RST}"; fi
  else
    svc="${RED}not installed${RST}"
  fi
  read_list; cnt=${#SUBS[@]}
  printf '%s\n' "${BOLD}${BLUE}╔══════════════════════════════════════════╗${RST}"
  printf '%s\n' "${BOLD}${BLUE}║${RST}   ${BOLD}Avahi mDNS Alias Manager${RST}                 ${BOLD}${BLUE}║${RST}"
  printf '%s\n' "${BOLD}${BLUE}╚══════════════════════════════════════════╝${RST}"
  printf ' Host name : %s\n Service   : %s\n Domains   : %s\n\n' \
    "${CYAN}${HOST_NAME}${RST}" "$svc" "${BOLD}${cnt}${RST}"
}

main_menu() {
  local entries=(
    "Install / update service"
    "List existing domains"
    "Add new domains"
    "Edit a domain"
    "Delete domains (multi-select)"
    "Change host name"
    "Clean $HOSTS"
    "Service status"
    "Uninstall service"
    "Quit"
  )
  while true; do
    header
    choose single "Main menu" "${entries[@]}" || { echo; ok "Bye."; exit 0; }
    echo
    case "$CHOICE" in
      0) action_install ;;
      1) action_list ;;
      2) action_add ;;
      3) action_edit ;;
      4) action_delete ;;
      5) action_change_host ;;
      6) action_clean_hosts ;;
      7) action_status ;;
      8) action_uninstall ;;
      9) ok "Bye."; exit 0 ;;
    esac
    pause
  done
}

# ---- go ----------------------------------------------------------------
ensure_host_name
main_menu

