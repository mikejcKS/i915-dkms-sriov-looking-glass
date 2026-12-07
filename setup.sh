#!/usr/bin/env bash
set -euo pipefail

# Automated Host Setup Script for Ubuntu 26.10 (Intel 12th Gen i7-1265U Iris Xe SR-IOV + Looking Glass)
# Run as your normal desktop user (script invokes sudo when needed).

if [[ "${EUID}" -eq 0 ]]; then
  echo "Please run this script as your regular desktop user, not directly as root."
  exit 1
fi

TARGET_USER="$(whoami)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== 1. Configuring /dev/shm/looking-glass via systemd-tmpfiles ==="
sudo tee /etc/tmpfiles.d/10-looking-glass.conf >/dev/null << EOF
f /dev/shm/looking-glass 0660 ${TARGET_USER} kvm -
EOF
sudo systemd-tmpfiles --create /etc/tmpfiles.d/10-looking-glass.conf
sudo chown "${TARGET_USER}:kvm" /dev/shm/looking-glass
sudo chmod 660 /dev/shm/looking-glass

echo "=== 2. Ensuring ${TARGET_USER} is in the kvm and libvirt groups ==="
sudo usermod -aG kvm,libvirt "${TARGET_USER}"

echo "=== 3. Adding AppArmor rule for /dev/shm/looking-glass ==="
APPARMOR_LOCAL="/etc/apparmor.d/local/abstractions/libvirt-qemu"
if [[ -f "${APPARMOR_LOCAL}" ]]; then
  if ! grep -qF "/dev/shm/looking-glass rw," "${APPARMOR_LOCAL}"; then
    echo "/dev/shm/looking-glass rw," | sudo tee -a "${APPARMOR_LOCAL}" >/dev/null
    sudo systemctl reload apparmor
  else
    echo "AppArmor rule already present."
  fi
else
  echo "Warning: ${APPARMOR_LOCAL} not found; skipping AppArmor update."
fi

echo "=== 4. Configuring Looking Glass client.ini (Right Ctrl escapeKey + Borders + Auto-Resize) ==="
mkdir -p "${HOME}/.config/looking-glass"
cat << 'EOF' > "${HOME}/.config/looking-glass/client.ini"
[input]
escapeKey=97

[win]
borderless=no
autoResize=yes
EOF

echo "=== 5. Creating Desktop Launcher for Wayland/XWayland Window Borders ==="
mkdir -p "${HOME}/.local/share/applications"
cat << 'EOF' > "${HOME}/.local/share/applications/looking-glass.desktop"
[Desktop Entry]
Name=Looking Glass (Win11)
Comment=Connect to Windows 11 VM with Intel Iris Xe SR-IOV
Exec=env WAYLAND_DISPLAY= looking-glass-client
Type=Application
Icon=video-display
Categories=System;Emulator;
EOF
chmod +x "${HOME}/.local/share/applications/looking-glass.desktop"

echo "=== 6. Checking Host Kernel SR-IOV Parameters ==="
if [[ -r /sys/module/i915/parameters/xelp_enable_ccs ]]; then
  CCS_VAL=$(cat /sys/module/i915/parameters/xelp_enable_ccs)
  VFS_VAL=$(cat /sys/module/i915/parameters/max_vfs)
  echo "i915 loaded -> xelp_enable_ccs=${CCS_VAL}, max_vfs=${VFS_VAL}"
  if [[ "${CCS_VAL}" != "Y" && "${CCS_VAL}" != "1" ]]; then
    echo "WARNING: i915.xelp_enable_ccs is not enabled! Add i915.xelp_enable_ccs=1 to your kernel cmdline."
  fi
else
  echo "Note: i915 module parameters not found (check if xe is loaded or kernel cmdline is pending reboot)."
fi

if [[ -f "${SCRIPT_DIR}/win11.xml" ]]; then
  echo "=== 7. Defining win11 libvirt domain from ${SCRIPT_DIR}/win11.xml ==="
  read -r -p "Define win11 domain in libvirt now? [y/N]: " DEFINE_REPLY
  if [[ "${DEFINE_REPLY}" =~ ^[Yy]$ ]]; then
    sudo virsh define "${SCRIPT_DIR}/win11.xml"
    echo "win11 domain defined successfully."
  fi
fi

echo ""
echo "Setup complete!"
echo "If you were newly added to the kvm/libvirt groups, log out and log back in before starting the VM."
