#!/usr/bin/env bash
set -euo pipefail

GROUP_NAME="nextgen-podman"
SHARED_ROOT="/home/shared/common"
SHARED_BASE="${SHARED_ROOT}/containers"
SHARED_IMAGES="${SHARED_BASE}/images"
SHARED_STORAGE_BASE="${SHARED_BASE}/storage"

SYSTEM_STORAGE_CONF="/etc/containers/storage.conf"
PULL_STORAGE_CONF="/etc/containers/storage-shared-images.conf"

[[ "$(id -u)" -eq 0 ]] || { echo "ERROR: run as root (e.g., sudo $0 user1 user2)" >&2; exit 1; }

# 1. Group
getent group "${GROUP_NAME}" >/dev/null || groupadd "${GROUP_NAME}"

# 2. Target users
TARGET_USERS=("$@")
if [[ "${#TARGET_USERS[@]}" -eq 0 ]]; then
  while IFS=: read -r uname _ uid _ _ home shell; do
    if [[ "${uid}" -ge 1000 && "${uid}" -lt 65534 && "${home}" != "/nonexistent" \
          && "${shell}" != */nologin && "${shell}" != */false ]]; then
      TARGET_USERS+=("${uname}")
    fi
  done < /etc/passwd
fi
[[ "${#TARGET_USERS[@]}" -gt 0 ]] || { echo "ERROR: no target users" >&2; exit 1; }

# 3. Shared directories
install -d -m 0755 -o root -g root "${SHARED_ROOT}"
install -d -m 0750 -o root -g "${GROUP_NAME}" "${SHARED_BASE}"
install -d -m 0755 -o root -g root "${SHARED_IMAGES}"        # RO for users
install -d -m 0711 -o root -g root "${SHARED_STORAGE_BASE}"  # users reach only their own leaf
chmod o+x /home/shared 2>/dev/null || true

# 4. System-wide storage.conf (single source of truth)
install -d -m 0755 /etc/containers
[[ -f "${SYSTEM_STORAGE_CONF}" ]] && \
  cp -a "${SYSTEM_STORAGE_CONF}" "${SYSTEM_STORAGE_CONF}.bak.$(date +%s)"

cat > "${SYSTEM_STORAGE_CONF}" <<EOF
[storage]
driver = "overlay"

# Rootful (root) defaults
graphroot = "/var/lib/containers/storage"
runroot = "/run/containers/storage"

# Rootless default: one private graphroot per numeric UID
rootless_storage_path = "${SHARED_STORAGE_BASE}/\$UID"

[storage.options]
# Shared read-only image store (visible to root and all rootless users)
additionalimagestores = [
  "${SHARED_IMAGES}"
]

[storage.options.overlay]
mountopt = "nodev"
EOF
chmod 0644 "${SYSTEM_STORAGE_CONF}"

# Config used ONLY to write into the shared image store
cat > "${PULL_STORAGE_CONF}" <<EOF
[storage]
driver = "overlay"
graphroot = "${SHARED_IMAGES}"
runroot = "/run/containers/shared-images"

[storage.options.overlay]
mountopt = "nodev"
EOF
chmod 0644 "${PULL_STORAGE_CONF}"

# 5. subid helper
next_subid() {
  awk -F: -v m=100000 '{e=$2+$3; if(e>m)m=e} END{print m}' "$1" 2>/dev/null || echo 100000
}

# 6. Per-user setup
for user in "${TARGET_USERS[@]}"; do
  id "${user}" >/dev/null 2>&1 || { echo "WARN: ${user} missing; skipping" >&2; continue; }

  usermod -aG "${GROUP_NAME}" "${user}"

  if ! grep -q "^${user}:" /etc/subuid 2>/dev/null; then
    s="$(next_subid /etc/subuid)"; usermod --add-subuids "${s}-$((s+65535))" "${user}"
  fi
  if ! grep -q "^${user}:" /etc/subgid 2>/dev/null; then
    s="$(next_subid /etc/subgid)"; usermod --add-subgids "${s}-$((s+65535))" "${user}"
  fi

  USER_UID="$(id -u "${user}")"
  USER_GROUP="$(id -gn "${user}")"
  USER_HOME="$(getent passwd "${user}" | cut -d: -f6)"
  USER_GRAPHROOT="${SHARED_STORAGE_BASE}/${USER_UID}"

  # Private graphroot named by numeric UID (parent is root-owned, so podman can't create it)
  install -d -m 0700 -o "${user}" -g "${USER_GROUP}" "${USER_GRAPHROOT}"

  # Human-readable name -> UID symlink (optional convenience for admins; root-owned)
  ln -sfn "${USER_UID}" "${SHARED_STORAGE_BASE}/${user}"

  # A per-user storage.conf would override the system file, so retire it
  USER_CONF="${USER_HOME}/.config/containers/storage.conf"
  if [[ -f "${USER_CONF}" ]]; then
    mv "${USER_CONF}" "${USER_CONF}.disabled.$(date +%s)"
    echo "Disabled per-user override for ${user}: ${USER_CONF}"
  fi
  echo "Configured ${user} (uid ${USER_UID}): graphroot=${USER_GRAPHROOT}"
done

# 7. Helper to populate the shared image store (root only)
cat > /usr/local/bin/podman-shared-pull <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "$(id -u)" -eq 0 ]] || { echo "run as root (sudo)" >&2; exit 1; }
umask 022
CONTAINERS_STORAGE_CONF=/etc/containers/storage-shared-images.conf podman pull "$@"
chmod -R a+rX /home/shared/common/containers/images
EOF
chmod 0755 /usr/local/bin/podman-shared-pull

# 8. SELinux
if command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce)" != "Disabled" ]]; then
  if command -v semanage >/dev/null 2>&1; then
    semanage fcontext -a -e /var/lib/containers "${SHARED_BASE}" 2>/dev/null || \
    semanage fcontext -m -e /var/lib/containers "${SHARED_BASE}"
  fi
  command -v restorecon >/dev/null 2>&1 && restorecon -R "${SHARED_BASE}"
fi

echo "Done. Users: ${TARGET_USERS[*]}"
echo "Users must re-login, then run: podman system migrate"