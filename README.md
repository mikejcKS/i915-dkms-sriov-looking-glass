# KVM / Libvirt Windows 11 GPU Passthrough Guide (Intel Iris Xe SR-IOV + Looking Glass)

Complete configuration and troubleshooting guide for passing through an **Intel 12th Gen (Alder Lake) Iris Xe iGPU** (`8086:46a8`) via **SR-IOV** to a **Windows 11** KVM/libvirt guest on **Ubuntu 26.10** (tested on a **Dell Latitude 7430** with Intel Core i7-1265U).

---

## Table of Contents

1. [Hardware & Environment](#1-hardware--environment)
2. [Host Kernel & SR-IOV Configuration (Ubuntu 26.10)](#2-host-kernel--sr-iov-configuration-ubuntu-2610)
3. [QEMU DMA Mapping Fix (`-22 Invalid argument`)](#3-qemu-dma-mapping-fix--22-invalid-argument)
4. [Fixing Windows Error Code 43 on Intel Iris Xe SR-IOV](#4-fixing-windows-error-code-43-on-intel-iris-xe-sr-iov)
5. [SPICE Audio & Clipboard Setup](#5-spice-audio--clipboard-setup)
6. [Looking Glass Setup (Shared Memory, VDD & Input)](#6-looking-glass-setup-shared-memory-vdd--input)
7. [Dell Latitude 7430 & Wayland Window Borders](#7-dell-latitude-7430--wayland-window-borders)
8. [Complete Working `win11.xml` Reference](#8-complete-working-win11xml-reference)

---

## 1. Hardware & Environment

* **Host Machine:** Dell Latitude 7430 (`1028:0b0b`)
* **Host CPU:** 12th Gen Intel Core i7-1265U (42-bit physical address width, 39-bit Intel VT-d IOMMU MGAW)
* **Host iGPU:** Intel Alder Lake-UP3 GT2 Iris Xe Graphics (`8086:46a8`, rev `0c`)
* **Host OS:** Ubuntu 26.10 (Kernel `7.3.x`, ZFS root, GNOME Wayland)
* **Hypervisor:** QEMU / KVM / libvirt (`pc-q35-11.0`, OVMF UEFI)
* **Guest OS:** Windows 11

---

## 2. Host Kernel & SR-IOV Configuration (Ubuntu 26.10)

Install `strongtz/i915-sriov-dkms` on the Ubuntu host. Use the `i915` driver rather than `xe` for 12th Gen Alder Lake Windows guests, and explicitly enable **Compute Command Streamer (`i915.xelp_enable_ccs=1`)**, which is disabled by default on Xe_LP platforms in newer `i915-sriov-dkms` releases and required by Windows drivers.

### Update GRUB Kernel Parameters

Edit `/etc/default/grub`:

```bash
sudo nano /etc/default/grub
```

Set `GRUB_CMDLINE_LINUX_DEFAULT`:

```text
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash intel_iommu=on i915.enable_guc=3 i915.max_vfs=7 i915.xelp_enable_ccs=1 module_blacklist=xe"
```

Apply and reboot:

```bash
sudo update-grub
sudo reboot
```

### Verify Host Parameters & VF Binding

> **Note for ZFS setups:** If `update-grub` does not update the active boot entry under ZFS/`zsys`, verify `/proc/cmdline` directly.

```bash
cat /proc/cmdline
cat /sys/module/i915/parameters/xelp_enable_ccs
cat /sys/module/i915/parameters/max_vfs
```

Create Virtual Functions (if not handled automatically by `sysfsutils` / `tmpfiles.d`) and confirm VF `00:02.1` is bound to `vfio-pci`:

```bash
echo 7 | sudo tee /sys/devices/pci0000:00/0000:00:02.0/sriov_numvfs
lspci -nnk -s 00:02.1
```

Expected output:

```text
00:02.1 VGA compatible controller [0300]: Intel Corporation Alder Lake-UP3 GT2 [Iris Xe Graphics] [8086:46a8] (rev 0c)
	Subsystem: Dell Device [1028:0b0b]
	Kernel driver in use: vfio-pci
	Kernel modules: i915, xe
```

*(Note: `0000:00:02.1: PCI peer-to-peer transactions on BARs are not supported.` in QEMU logs is informational and harmless.)*

---

## 3. QEMU DMA Mapping Fix (`-22 Invalid argument`)

### Symptom

```text
qemu-system-x86_64: warning: vfio_container_dma_map(0x..., 0x382000000000, 0x20000000, 0x...) = -22 (Invalid argument)
```

### Root Cause

The i7-1265U reports 42 bits of CPU physical address space, causing OVMF to place the 64-bit PCIe BAR above 40 bits (`0x382000000000`), while the Alder Lake mobile Intel VT-d IOMMU caps out at a **39-bit guest address width (`MGAW`)**.

### Fix

Clamp `<maxphysaddr>` to `39` bits inside the `<cpu>` block of `virsh edit win11`:

```xml
<cpu mode='host-passthrough' check='none' migratable='on'>
  <maxphysaddr mode='passthrough' limit='39'/>
</cpu>
```

---

## 4. Fixing Windows Error Code 43 on Intel Iris Xe SR-IOV

To prevent **Error Code 43** in Windows 11 Device Manager on Dell Alder Lake hardware, apply all of the following rules together:

1. **Assign Guest PCI Address `bus='0x00' slot='0x02' function='0x0'` to the VF:**
   Intel's Windows driver expects the iGPU on Bus 0, Slot 2. Move `pcie-root-port` controllers `1`–`8` off `slot='0x02'` (e.g., to `slot='0x05'`) so `slot='0x02'` is free for the VF.
2. **Do NOT Attach a Custom GOP/VBIOS `<rom file=.../>` to the VF:**
   Patched full-IGD ROMs (`RKL_TGL_ADL_RPL_GOPv17_igd.rom`) cause initialization failures on SR-IOV VFs. Omit `<rom file=.../>` inside `<hostdev>`.
3. **Use `<hyperv mode='passthrough'/>`:**
   On Dell laptops (`1028:0b0b`), replacing `<hyperv mode='custom'>` (and disabling `evmcs`/`avic`) with `<hyperv mode='passthrough'/>` resolves platform detection conflicts.
4. **Disable Windows Hyper-V & Memory Integrity (VBS):**
   Inside Windows 11, disable **Hyper-V**, **Virtual Machine Platform**, and **Core Isolation -> Memory Integrity** so `msinfo32.exe` reports *Virtualization-based security: Not enabled*.
5. **Use a Compatible Generic Intel Graphics Driver:**
   Avoid Dell OEM drivers (e.g., `32.0.101.7092`) and newer broken generic builds (`> 32.0.101.8314`). Install generic Intel driver **`32.0.101.6460`** or **`32.0.101.8314`**.

---

## 5. SPICE Audio & Clipboard Setup

### Audio

Change `<audio id='1' type='none'/>` to `spice` so QEMU routes ICH9 HD Audio to your Ubuntu PipeWire/PulseAudio session:

```xml
<sound model='ich9'>
  <address type='pci' domain='0x0000' bus='0x00' slot='0x1b' function='0x0'/>
</sound>
<audio id='1' type='spice'/>
```

### Clipboard

1. Ensure `<channel type='spicevmc'>` (`com.redhat.spice.0`) and `<clipboard copypaste='yes'/>` are configured in your XML.
2. Install the **VirtIO Serial Driver** (`vioserial\w11\amd64`) and **`virtio-win-guest-tools.exe`** from `virtio-win-0.1.285.iso` inside Windows 11.
3. Verify both **`spice-vdagentd.exe`** (service) and **`spice-vdagent.exe`** (user process) are running in Windows.

---

## 6. Looking Glass Setup (Shared Memory, VDD & Input)

### Step 1: Host Shared Memory (`ivshmem`) & AppArmor

Create `/etc/tmpfiles.d/10-looking-glass.conf` (replace `YOUR_USERNAME` with your Ubuntu username):

```bash
sudo tee /etc/tmpfiles.d/10-looking-glass.conf << EOF
f /dev/shm/looking-glass 0660 $(whoami) kvm -
EOF
sudo systemd-tmpfiles --create /etc/tmpfiles.d/10-looking-glass.conf
sudo usermod -aG kvm $(whoami)
```

Allow QEMU to access `/dev/shm/looking-glass` in Ubuntu AppArmor:

```bash
echo "/dev/shm/looking-glass rw," | sudo tee -a /etc/apparmor.d/local/abstractions/libvirt-qemu
sudo systemctl reload apparmor
```

### Step 2: Install Looking Glass Client Build Dependencies

```bash
sudo apt update
sudo apt install -y binutils-dev cmake fonts-dejavu-core libfontconfig-dev   gcc g++ pkg-config libegl-dev libgl-dev libgles-dev libspice-protocol-dev   nettle-dev libx11-dev libxcursor-dev libxi-dev libxinerama-dev   libxpresent-dev libxss-dev libxkbcommon-dev libwayland-dev wayland-protocols   libpipewire-0.3-dev libpulse-dev libsamplerate0-dev libdecor-0-dev
```

Download the source from [looking-glass.io/downloads](https://looking-glass.io/downloads) and compile:

```bash
mkdir -p client/build && cd client/build
cmake -DENABLE_LIBDECOR=ON ..
make -j$(nproc)
sudo make install
```

### Step 3: Libvirt XML Devices for Looking Glass

* **Shared Memory (`ivshmem`):** Add 64 MB shared memory on a free PCI slot (`0x04`):
  ```xml
  <shmem name='looking-glass'>
    <model type='ivshmem-plain'/>
    <size unit='M'>64</size>
    <address type='pci' domain='0x0000' bus='0x00' slot='0x04' function='0x0'/>
  </shmem>
  ```
* **SPICE TCP Listener:** Bind SPICE to `127.0.0.1:5900` so `looking-glass-client` can connect:
  ```xml
  <graphics type='spice' port='5900' autoport='no' listen='127.0.0.1'>
    <listen type='address' address='127.0.0.1'/>
    <image compression='off'/>
    <clipboard copypaste='yes'/>
  </graphics>
  ```
* **VirtIO Input (`vioinput`):** Replace USB tablet devices with VirtIO mouse/keyboard to avoid USB selective suspend freezes:
  ```xml
  <input type='mouse' bus='virtio'/>
  <input type='keyboard' bus='virtio'/>
  ```
* **Disable Virtual Video Adapter:** Once the Windows Virtual Display Driver is working, set `<video>` to `none`:
  ```xml
  <video>
    <model type='none'/>
  </video>
  ```

### Step 4: Windows 11 Guest Setup

1. **Install Looking Glass Host & IVSHMEM Driver:** Run `looking-glass-host-setup.exe` (matching your Linux client version). It automatically installs the signed IVSHMEM driver and registers the **Looking Glass (host)** service.
2. **Install Virtual Display Driver (VDD):** Install **Virtual Display Driver** (`VirtualDrivers/Virtual-Display-Driver`). Open **VDD Control** as Administrator, install the driver, and click **Add Virtual Display** so Windows attaches a virtual monitor to the Iris Xe VF.
3. **Set Virtual Display as Primary:** Open **Windows Display Settings** (or press `Win + P` -> *Second screen only*), set the virtual display as your main display, and restart the **Looking Glass (host)** service in `services.msc`.

---

## 7. Dell Latitude 7430 & Wayland Window Borders

### Capture Key Remapping (No Scroll Lock Key)

The Dell Latitude 7430 lacks a physical Scroll Lock key (`Fn + S` is the firmware shortcut). Remap Looking Glass's capture toggle key to **Right Ctrl** (`escapeKey=97`) and configure window borders/auto-resize in `~/.config/looking-glass/client.ini`:

```bash
mkdir -p ~/.config/looking-glass
cat << 'EOF' > ~/.config/looking-glass/client.ini
[input]
escapeKey=97

[win]
borderless=no
autoResize=yes
EOF
```

### Window Borders on Ubuntu 26.10 GNOME Wayland

If `looking-glass-client` was built without `ENABLE_LIBDECOR=ON`, GNOME Wayland will not draw window borders. Force XWayland mode by unsetting `WAYLAND_DISPLAY`:

```bash
WAYLAND_DISPLAY= looking-glass-client win:borderless=no win:autoResize=yes
```

Optional desktop entry (`~/.local/share/applications/looking-glass.desktop`):

```ini
[Desktop Entry]
Name=Looking Glass (Win11)
Exec=env WAYLAND_DISPLAY= looking-glass-client win:borderless=no win:autoResize=yes
Type=Application
Icon=video-display
Categories=System;Emulator;
```

---

## 8. Complete Working `win11.xml` Reference

```xml
<domain type='kvm'>
  <name>win11</name>
  <uuid>b07b735c-72ea-4637-8bbe-f1682ebb46a1</uuid>
  <metadata>
    <libosinfo:libosinfo xmlns:libosinfo="http://libosinfo.org/xmlns/libvirt/domain/1.0">
      <libosinfo:os id="http://microsoft.com/win/11"/>
    </libosinfo:libosinfo>
  </metadata>
  <memory unit='KiB'>8388608</memory>
  <currentMemory unit='KiB'>8388608</currentMemory>
  <vcpu placement='static'>4</vcpu>
  <os firmware='efi'>
    <type arch='x86_64' machine='pc-q35-11.0'>hvm</type>
    <firmware>
      <feature enabled='yes' name='enrolled-keys'/>
      <feature enabled='no' name='secure-boot'/>
    </firmware>
    <loader readonly='yes' secure='yes' type='pflash' format='raw'>/usr/share/OVMF/OVMF_CODE_4M.ms.fd</loader>
    <nvram template='/usr/share/OVMF/OVMF_VARS_4M.ms.fd' templateFormat='raw' format='raw'>/var/lib/libvirt/qemu/nvram/win11_VARS.fd</nvram>
    <boot dev='hd'/>
  </os>
  <features>
    <acpi/>
    <apic/>
    <hyperv mode='passthrough'/>
    <vmport state='off'/>
    <smm state='on'/>
  </features>
  <cpu mode='host-passthrough' check='none' migratable='on'>
    <maxphysaddr mode='passthrough' limit='39'/>
  </cpu>
  <clock offset='localtime'>
    <timer name='rtc' tickpolicy='catchup'/>
    <timer name='pit' tickpolicy='delay'/>
    <timer name='hpet' present='no'/>
    <timer name='hypervclock' present='yes'/>
  </clock>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>
  <pm>
    <suspend-to-mem enabled='no'/>
    <suspend-to-disk enabled='no'/>
  </pm>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2' discard='unmap'/>
      <source file='/var/lib/libvirt/images/win11.qcow2'/>
      <target dev='sda' bus='sata'/>
      <address type='drive' controller='0' bus='0' target='0' unit='0'/>
    </disk>
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='/var/lib/libvirt/images/virtio-win-0.1.285.iso'/>
      <target dev='sdb' bus='sata'/>
      <readonly/>
      <address type='drive' controller='0' bus='0' target='0' unit='1'/>
    </disk>
    <controller type='usb' index='0' model='qemu-xhci' ports='15'>
      <address type='pci' domain='0x0000' bus='0x02' slot='0x00' function='0x0'/>
    </controller>
    <controller type='pci' index='0' model='pcie-root'/>
    <controller type='pci' index='1' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='1' port='0x10'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x0' multifunction='on'/>
    </controller>
    <controller type='pci' index='2' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='2' port='0x11'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x1'/>
    </controller>
    <controller type='pci' index='3' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='3' port='0x12'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x2'/>
    </controller>
    <controller type='pci' index='4' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='4' port='0x13'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x3'/>
    </controller>
    <controller type='pci' index='5' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='5' port='0x14'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x4'/>
    </controller>
    <controller type='pci' index='6' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='6' port='0x15'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x5'/>
    </controller>
    <controller type='pci' index='7' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='7' port='0x16'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x6'/>
    </controller>
    <controller type='pci' index='8' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='8' port='0x17'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x7'/>
    </controller>
    <controller type='pci' index='9' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='9' port='0x18'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x0' multifunction='on'/>
    </controller>
    <controller type='pci' index='10' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='10' port='0x19'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x1'/>
    </controller>
    <controller type='pci' index='11' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='11' port='0x1a'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x2'/>
    </controller>
    <controller type='pci' index='12' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='12' port='0x1b'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x3'/>
    </controller>
    <controller type='pci' index='13' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='13' port='0x1c'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x4'/>
    </controller>
    <controller type='pci' index='14' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='14' port='0x1d'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x5'/>
    </controller>
    <controller type='sata' index='0'>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x1f' function='0x2'/>
    </controller>
    <controller type='virtio-serial' index='0'>
      <address type='pci' domain='0x0000' bus='0x03' slot='0x00' function='0x0'/>
    </controller>
    <interface type='bridge'>
      <mac address='52:54:00:47:d0:92'/>
      <source bridge='br-wifi'/>
      <model type='virtio'/>
      <address type='pci' domain='0x0000' bus='0x01' slot='0x00' function='0x0'/>
    </interface>
    <serial type='pty'>
      <target type='isa-serial' port='0'>
        <model name='isa-serial'/>
      </target>
    </serial>
    <console type='pty'>
      <target type='serial' port='0'/>
    </console>
    <channel type='spicevmc'>
      <target type='virtio' name='com.redhat.spice.0'/>
      <address type='virtio-serial' controller='0' bus='0' port='1'/>
    </channel>
    <input type='mouse' bus='virtio'/>
    <input type='keyboard' bus='virtio'/>
    <input type='mouse' bus='ps2'/>
    <input type='keyboard' bus='ps2'/>
    <tpm model='tpm-crb'>
      <backend type='emulator' version='2.0'/>
    </tpm>
    <graphics type='spice' port='5900' autoport='no' listen='127.0.0.1'>
      <listen type='address' address='127.0.0.1'/>
      <image compression='off'/>
      <clipboard copypaste='yes'/>
    </graphics>
    <sound model='ich9'>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x1b' function='0x0'/>
    </sound>
    <audio id='1' type='spice'/>
    <video>
      <model type='none'/>
    </video>
    <hostdev mode='subsystem' type='pci' managed='yes'>
      <source>
        <address domain='0x0000' bus='0x00' slot='0x02' function='0x1'/>
      </source>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x02' function='0x0'/>
    </hostdev>
    <shmem name='looking-glass'>
      <model type='ivshmem-plain'/>
      <size unit='M'>64</size>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x04' function='0x0'/>
    </shmem>
    <redirdev bus='usb' type='spicevmc'>
      <address type='usb' bus='0' port='2'/>
    </redirdev>
    <redirdev bus='usb' type='spicevmc'>
      <address type='usb' bus='0' port='3'/>
    </redirdev>
    <watchdog model='itco' action='reset'/>
    <memballoon model='virtio'>
      <address type='pci' domain='0x0000' bus='0x04' slot='0x00' function='0x0'/>
    </memballoon>
  </devices>
</domain>
