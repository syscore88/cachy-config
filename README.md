# 🏔️ CachyOS Post-Install Setup Script

A comprehensive, automated Bash post-installation script for **CachyOS**. It handles system updates, optimizes `pacman`, detects your GPU and installs matching 32-bit drivers, safely removes unwanted default desktop apps, installs a curated set of development, multimedia, gaming, and virtualization packages (from official repos, Flathub, and the AUR), patches virtually any bootloader, and configures key system services.

The script auto-detects the system language (Polish/English) from `LC_ALL`/`LC_MESSAGES`/`LANG` and displays all status messages and prompts accordingly.

---

## 🚀 Script Features

- **Temporary Passwordless Privileges (`sudo` & `run0`)**: Prompts for your password once at the start, then configures either a temporary `/etc/sudoers.d/` rule (validated with `visudo` and kept alive in the background) or a temporary `polkit` rule for `run0`-based setups. All temporary rules are automatically cleaned up on exit or interruption.
- **PackageKit & Pacman Lock Protection**: Temporarily stops and masks `packagekit` during package operations and waits for `/var/lib/pacman/db.lck` to clear before invoking `pacman`/`paru`, preventing package manager lock conflicts. `packagekit` is automatically unmasked afterward.
- **GPU Detection & 32-bit Driver Setup**: Detects NVIDIA, AMD, and Intel GPUs (including hybrid multi-GPU setups) via `lspci` and installs the matching `lib32-*` Mesa/Vulkan/driver packages (with a safe Mesa/OpenCL/Vulkan fallback if no known GPU is detected).
- **Pacman Optimization**: Disables `CheckSpace` and adds `NoExtract` rules in `/etc/pacman.conf` to skip unneeded locales (keeping `pl*` and `en*`), man pages, docs, info pages, gtk-doc, help files, and CUPS docs, then installs `cups`.
- **Cloudflare Malware-Blocking DNS**: Configures Cloudflare's malware-blocking DNS (`1.1.1.2` / `1.0.0.2` + IPv6 `2606:4700:4700::1112` / `2606:4700:4700::1002`) via `systemd-resolved` (when active) or NetworkManager global config, and applies it directly to the active physical network connection.
- **Curated Package Stack**: Performs a full `pacman -Syu` upgrade, auto-detects installed kernels to install matching `*-headers` for DKMS, and installs curated sets of:
  - **System & Dev tools**: `clang`, `llvm`, `cmake`, `meson`, `ninja`, `just`, `python-pip`, `partitionmanager`, `bleachbit`, `mc`, `timeshift`, `fwupd`, `ventoy-bin`, `cdemu` (with daemon/autostart disabled by default), `dmemcg-booster`, `profile-sync-daemon`, etc.
  - **Browsers, Office & Media**: `firefox`, `brave-origin-bin`, `libreoffice-fresh` (+ Polish language/spellcheck), `ghostwriter`, `opencode-desktop`, `vlc` (`vlc-plugins-all`), `gimp` (+ `gmic`), `krita`, `kdenlive`, `handbrake`, `audacity`, `qmmp`, `mixxx`, `discord`, `telegram-desktop`, `qbittorrent`, plus full GStreamer/`ffmpeg`/`x264` codecs.
  - **Gaming**: `wine-staging`, `winetricks`, `gamemode`, `gamescope`, `mangohud`, `vkd3d`, `faugus-launcher`, `lsfg-vk`, plus 32-bit audio/graphics/gaming libraries.
  - **Virtualization**: `virt-manager`, `qemu-desktop`, `libvirt`, `edk2-ovmf`.
- **Flatpak & AUR (`paru`)**: Adds Flathub and installs **Flatseal**; ensures `paru` is installed and uses it to install AUR packages (`google-chrome`, `makeself`).
- **Universal Bootloader & Kernel Cmdline Configuration**: Auto-detects any present boot mechanism — **UKI (Unified Kernel Image)**, **systemd-boot** (including `sdboot-manage`), **GRUB**, **Limine**, **rEFInd**, or raw **EFISTUB** entries — sets the boot timeout to `0` (`-1` on rEFInd), appends silent-boot and performance kernel parameters (`quiet splash loglevel=3 systemd.show_status=false rd.udev.log_level=3 vt.global_cursor_default=0 plymouth.ignore-serial-consoles mitigations=off`), and regenerates configs/UKI initramfs where needed.
- **Virtualization, Services & Firewall**: Enables `geoclue` and `libvirtd`, disables Bluetooth USB autosuspend (`btusb`), sets up and autostarts the default `libvirt` NAT network (automatically switching from `192.168.122.0/24` to `192.168.150.0/24` on subnet conflict), configures UFW rules for `virbr0` and SSH (detecting custom SSH ports), imports pre-configured `virt-manager` `dconf` settings (`host-passthrough`, UEFI, SPICE, XML editor), and adds the current user to the `libvirt` and `kvm` groups.
- **Dotfiles & Helper Copy**: Automatically copies optional `.update.sh`, `.local/`, and `.config/` from the script directory into `$HOME`.
- **Progress Bar & Error Logging**: Displays an adaptive terminal progress bar across **4 phases / 10 steps**. If any error, warning, or failed package occurs, a detailed log is saved to `~/install_error_<timestamp>.log`.
- **Optional Reboot Prompt**: Asks **"Do you want to restart the system now? [Y/N]"** (or **`[T/N]`** in Polish) upon completion.

---

## 🔍 Module Details

### 1. Phase 1/4 — Preparing
Verifies the script is **not** run as root, configures temporary passwordless privileges (`sudoers` or `run0`/`polkit`), masks `packagekit`, runs a full `pacman -Syu`, detects GPU vendor(s) via `lspci`, copies optional dotfiles (`.update.sh`, `.local/`, `.config/`), removes bloatware and leftover user data, disables KWallet on KDE, applies `pacman.conf` optimizations, installs `cups`, and configures Cloudflare DNS.

### 2. Phase 2/4 — Installing
Detects installed Linux kernels and queues matching `*-headers`, deduplicates and validates package lists via `pacman -Si`, installs system packages, 32-bit/GPU libraries, and multimedia codecs, disables `cdemu-daemon` and `gcdemu` autostart, sets up Flathub + Flatseal, and installs AUR packages via `paru`.

### 3. Phase 3/4 — Optimizing
Unmasks `packagekit`, detects every active bootloader (`UKI`, `systemd-boot`, `GRUB`, `Limine`, `rEFInd`, `EFISTUB`) and patches boot timeouts and kernel command-line arguments (rebuilding UKI images with `mkinitcpio -P` when modified), enables `geoclue`, disables `btusb` autosuspend, sets up `libvirtd` and its NAT network with conflict fallback, updates `ufw` rules (if installed), loads `virt-manager` `dconf` defaults, and adds the user to `libvirt`/`kvm`.

### 4. Phase 4/4 — Finalizing
Reports any packages that failed to install, writes `~/install_error_<timestamp>.log` if warnings/errors occurred, prompts for an optional system reboot, and cleans up all temporary privilege rules and temp files via the `EXIT` trap.

---

## 🚀 How to Run

1. Clone the repository to your disk
   ```bash
   git clone https://github.com/syscore88/cachy-config.git
   ```

2. Navigate to the folder
   ```bash
   cd cachy-config
   ```

3. Make the script executable
   ```bash
   chmod +x install.sh
   ```

4. Run the script
   > ⚠️ **IMPORTANT:** Run the script as a **regular user** (NOT as root/sudo). The script will ask for the administrator password at the start to configure temporary elevated privileges.
   ```bash
   ./install.sh
   ```

---

### ☕ Support the Project

If you find this tool helpful and it saved you some time, consider buying me a coffee to support further development!

[![Buy Me A Coffee](https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png)](https://buymeacoffee.com/bartekszczecinski)

---

If you find this project useful, leave a star! ⭐

---

## ⚠️ Requirements & Notes

- A base **CachyOS** installation with `pacman` and an active internet connection (packages are pulled from CachyOS/Arch repos, Flathub, and the AUR via `paru`).
- `sudo` or `run0` access for the current user.
- The following optional files/directories, placed alongside `install.sh`, are copied automatically if present: `.update.sh`, `.local/`, `.config/`.
- The script **installs a large number of packages** (development, office, multimedia, gaming, and full KVM/QEMU virtualization stacks) and includes Polish localization packages (`firefox-i18n-pl`, `libreoffice-fresh-pl`, `hunspell-pl`) — review `SYSTEM_PKGS` and `AUR_PKGS` before running if you want a lighter or differently localized setup.
- Bootloader configuration modifies bootloader files directly and adds `mitigations=off` to the kernel command line for maximum performance (which disables CPU hardware vulnerability mitigations); remove it from `CMDLINE` in `install.sh` if you prefer default security mitigations.
- On failure or warning, check the generated `~/install_error_<timestamp>.log` file in your home directory for full details.
