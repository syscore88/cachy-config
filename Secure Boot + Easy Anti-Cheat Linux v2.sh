#!/usr/bin/env bash

set -euo pipefail

detect_system_lang() {
    local sys_lang="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
    sys_lang="${sys_lang//\"/}"
    sys_lang="${sys_lang//\'/}"
    if [[ "$sys_lang" == pl* ]]; then
        echo "pl"
    else
        echo "en"
    fi
}
SCRIPT_LANG="$(detect_system_lang)"

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; BLU=$'\e[34m'; RST=$'\e[0m'
_pick_msg() { [[ "$SCRIPT_LANG" == "pl" ]] && echo "$1" || echo "$2"; }
info() { local m; m="$(_pick_msg "$1" "$2")"; echo "${GRN}[+]${RST} $m"; }
warn() { local m; m="$(_pick_msg "$1" "$2")"; echo "${YLW}[!]${RST} $m"; }
die()  { local m; m="$(_pick_msg "$1" "$2")"; echo "${RED}[x]${RST} $m" >&2; exit 1; }

SUDO_KEEPALIVE_PID=""
DO_REBOOT=0
REBOOT_TO_FIRMWARE=0

cleanup_on_exit() {
    local exit_code=$?
    if [[ -n "${SUDO_KEEPALIVE_PID:-}" ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    if [[ "$exit_code" -eq 0 && "${DO_REBOOT:-0}" == "1" ]]; then
        if [[ "${REBOOT_TO_FIRMWARE:-0}" == "1" ]]; then
            sudo systemctl reboot --firmware-setup || sudo systemctl reboot
        else
            sudo systemctl reboot
        fi
    else
        sudo -k 2>/dev/null || true
    fi
}
trap cleanup_on_exit EXIT

MODE=""
WITH_EAC=""
WITH_FWUPD=1
USE_MICROSOFT=1
FIRMWARE_BUILTIN="auto"
SKIP_UPDATE=0
NO_FIRMWARE_SETUP=0
GRUB_ID="cachyos"
SIGNED_COUNT=0

usage() {
    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        cat <<EOF
Użycie: $0 [opcje]
  --mode=limine|systemd-boot|refind|grub   wymuś menedżer rozruchu (domyślnie autodetekcja)
  --eac                                    instaluj Secure Boot + Easy Anti-Cheat (bez pytania)
  --no-eac                                 instaluj tylko Secure Boot (bez pytania)
  --no-fwupd                               pomiń podpisywanie i konfigurację fwupd
  --no-microsoft                           nie dodawaj kluczy Microsoft (tylko z --no-eac)
  --no-firmware-builtin                    nie używaj --firmware-builtin (tylko z --no-eac)
  --firmware-builtin                       wymuś --firmware-builtin (tylko z --no-eac)
  --skip-update                            pomiń pełną aktualizację systemu (pacman -Syu)
  --no-firmware-setup                      zamiast restartu do UEFI wykonaj zwykły restart
  -h, --help                               pomoc
EOF
    else
        cat <<EOF
Usage: $0 [options]
  --mode=limine|systemd-boot|refind|grub   force boot manager (autodetected by default)
  --eac                                    install Secure Boot + Easy Anti-Cheat (skip prompt)
  --no-eac                                 install Secure Boot only (skip prompt)
  --no-fwupd                               skip fwupd signing and configuration
  --no-microsoft                           do not enroll Microsoft keys (--no-eac only)
  --no-firmware-builtin                    do not use --firmware-builtin (--no-eac only)
  --firmware-builtin                       force --firmware-builtin (--no-eac only)
  --skip-update                            skip full system update (pacman -Syu)
  --no-firmware-setup                      perform a regular reboot instead of rebooting into UEFI
  -h, --help                               help
EOF
    fi
}

for arg in "$@"; do
    case "$arg" in
        --mode=*) MODE="${arg#--mode=}" ;;
        --eac) WITH_EAC=1 ;;
        --no-eac) WITH_EAC=0 ;;
        --no-fwupd) WITH_FWUPD=0 ;;
        --no-microsoft) USE_MICROSOFT=0 ;;
        --no-firmware-builtin) FIRMWARE_BUILTIN="no" ;;
        --firmware-builtin) FIRMWARE_BUILTIN="yes" ;;
        --skip-update) SKIP_UPDATE=1 ;;
        --no-firmware-setup) NO_FIRMWARE_SETUP=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; die "Nieznana opcja: $arg" "Unknown option: $arg" ;;
    esac
done

case "$MODE" in
    ""|limine|systemd-boot|refind|grub) ;;
    *) die "Nieprawidłowy tryb: $MODE" "Invalid mode: $MODE" ;;
esac

[[ $EUID -ne 0 ]] || die "Nie uruchamiaj skryptu jako root. Uruchom jako zwykły użytkownik z sudo." \
                         "Do not run this script as root. Run it as a regular user with sudo."
command -v sudo >/dev/null 2>&1 || die "Brak polecenia sudo." "sudo command not found."
[[ -d /sys/firmware/efi ]] || die "System nie jest uruchomiony w trybie UEFI." "The system is not booted in UEFI mode."
command -v pacman >/dev/null 2>&1 || die "Brak polecenia pacman (wymagany CachyOS / Arch)." "pacman command not found (CachyOS / Arch required)."

if [[ -r /etc/os-release ]] && ! grep -qi 'cachyos' /etc/os-release; then
    warn "Nie wykryto CachyOS w /etc/os-release - kontynuuję na własną odpowiedzialność." \
         "CachyOS was not detected in /etc/os-release - continuing at your own risk."
fi

detect_board_vendor() {
    local v=""
    if [[ -r /sys/devices/virtual/dmi/id/board_vendor ]]; then
        v="$(cat /sys/devices/virtual/dmi/id/board_vendor 2>/dev/null || true)"
    fi
    if [[ -z "$v" && -r /sys/devices/virtual/dmi/id/sys_vendor ]]; then
        v="$(cat /sys/devices/virtual/dmi/id/sys_vendor 2>/dev/null || true)"
    fi
    echo "$v"
}

is_steam_deck() {
    local p=""
    if [[ -r /sys/devices/virtual/dmi/id/product_name ]]; then
        p="$(cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null || true)"
    fi
    grep -qiE '^(Jupiter|Galileo|Steam Deck)$' <<< "$p"
}

if is_steam_deck; then
    die "Steam Deck nie ma standardowego przełącznika Secure Boot w UEFI - przerywam ze względów bezpieczeństwa." \
        "Steam Deck has no standard Secure Boot toggle in UEFI - aborting for safety."
fi

ask_eac_mode() {
    local choice=""
    while true; do
        if [[ "$SCRIPT_LANG" == "pl" ]]; then
            echo "${BLU}==> Wybierz tryb konfiguracji:${RST}"
            echo "  1) Tylko Secure Boot"
            echo "  2) Secure Boot + Easy Anti-Cheat (Linux v2)"
            echo -en "${BLU}==> Wybór [1/2]: ${RST}"
        else
            echo "${BLU}==> Choose setup mode:${RST}"
            echo "  1) Secure Boot only"
            echo "  2) Secure Boot + Easy Anti-Cheat (Linux v2)"
            echo -en "${BLU}==> Choice [1/2]: ${RST}"
        fi
        if [[ -r /dev/tty ]]; then
            if ! read -r choice < /dev/tty; then
                die "Przerwano wybór trybu." "Mode selection aborted."
            fi
        else
            if ! read -r choice; then
                die "Przerwano wybór trybu." "Mode selection aborted."
            fi
        fi
        case "$choice" in
            1)
                WITH_EAC=0
                info "Wybrano: tylko Secure Boot." "Selected: Secure Boot only."
                return 0
                ;;
            2)
                WITH_EAC=1
                info "Wybrano: Secure Boot + Easy Anti-Cheat (Linux v2)." \
                     "Selected: Secure Boot + Easy Anti-Cheat (Linux v2)."
                return 0
                ;;
            *)
                warn "Wpisz 1 lub 2." "Enter 1 or 2."
                ;;
        esac
    done
}

if [[ -z "$WITH_EAC" ]]; then
    ask_eac_mode
fi

BOARD_VENDOR="$(detect_board_vendor)"
IS_ASUS=0
IS_GIGABYTE=0
IS_MSI=0
if grep -qiE 'asus|asustek' <<< "$BOARD_VENDOR"; then
    IS_ASUS=1
elif grep -qi 'gigabyte' <<< "$BOARD_VENDOR"; then
    IS_GIGABYTE=1
elif grep -qiE 'msi|micro-star' <<< "$BOARD_VENDOR"; then
    IS_MSI=1
fi

ask_reboot_and_exit() {
    local to_fw="${1:-0}"
    local prompt=""
    local choice=""

    if [[ "$to_fw" -eq 1 && "$NO_FIRMWARE_SETUP" -eq 0 ]]; then
        REBOOT_TO_FIRMWARE=1
        if [[ "$SCRIPT_LANG" == "pl" ]]; then
            prompt="Czy chcesz teraz zrestartować system do ustawień UEFI? [T/N]: "
        else
            prompt="Do you want to reboot into UEFI firmware settings now? [Y/N]: "
        fi
    else
        REBOOT_TO_FIRMWARE=0
        if [[ "$SCRIPT_LANG" == "pl" ]]; then
            prompt="Czy chcesz teraz zrestartować system? [T/N]: "
        else
            prompt="Do you want to restart the system now? [Y/N]: "
        fi
    fi

    echo -en "${BLU}==> ${prompt}${RST}"
    if [[ -r /dev/tty ]]; then
        read -r choice < /dev/tty || choice=""
    else
        read -r choice || choice=""
    fi
    case "$choice" in
        [YyTt]*)
            DO_REBOOT=1
            ;;
    esac
    exit 0
}

print_uefi_setup_mode_hints() {
    if [[ $IS_ASUS -eq 1 ]]; then
        warn "ASUS: Boot -> Secure Boot -> Secure Boot Mode: Custom -> Key Management -> Delete all Secure Boot Variables." \
             "ASUS: Boot -> Secure Boot -> Secure Boot Mode: Custom -> Key Management -> Delete all Secure Boot Variables."
    elif [[ $IS_MSI -eq 1 ]]; then
        warn "MSI: Secure Boot Mode: Custom, kompatybilność: Maximum Security, następnie usuń klucze w Key Management." \
             "MSI: Secure Boot Mode: Custom, compatibility: Maximum Security, then delete keys in Key Management."
    elif [[ $IS_GIGABYTE -eq 1 ]]; then
        warn "Gigabyte: wybierz Reset to Setup Mode, odrzuć 'Reset without saving', zapisz (Save & Exit) i wybierz bootloader w Boot Override." \
             "Gigabyte: select Reset to Setup Mode, reject 'Reset without saving', Save & Exit and pick your bootloader in Boot Override."
    else
        warn "W UEFI przełącz Secure Boot w tryb Setup Mode (Reset to Setup Mode / wyczyść klucze) i pozostaw Secure Boot wyłączony." \
             "In UEFI switch Secure Boot to Setup Mode (Reset to Setup Mode / clear keys) and keep Secure Boot disabled."
    fi
}

print_uefi_enable_hints() {
    if [[ $IS_ASUS -eq 1 ]]; then
        warn "ASUS: aby włączyć Secure Boot ustaw Boot -> Secure Boot -> OS Type: Windows UEFI Mode oraz Secure Boot Mode: Custom." \
             "ASUS: to enable Secure Boot set Boot -> Secure Boot -> OS Type: Windows UEFI Mode and Secure Boot Mode: Custom."
    elif [[ $IS_MSI -eq 1 ]]; then
        warn "MSI: ustaw Secure Boot Mode: Custom, Maximum Security i włącz Secure Boot." \
             "MSI: set Secure Boot Mode: Custom, Maximum Security and enable Secure Boot."
    fi
}

sudo -v

(
    set +e
    trap - ERR
    while kill -0 "$$" 2>/dev/null; do
        sleep 50
        kill -0 "$$" 2>/dev/null || exit 0
        sudo -n -v 2>/dev/null || exit 0
    done
) </dev/null >/dev/null 2>&1 &
SUDO_KEEPALIVE_PID=$!

if [[ $WITH_EAC -eq 1 ]]; then
    if [[ $SKIP_UPDATE -eq 0 ]]; then
        info "Aktualizacja systemu i instalacja wymaganych pakietów (sbctl, efibootmgr, cachyos-settings)..." \
             "Updating system and installing required packages (sbctl, efibootmgr, cachyos-settings)..."
        sudo pacman -Syu --needed --noconfirm sbctl efibootmgr cachyos-settings
    else
        info "Instalacja wymaganych pakietów (sbctl, efibootmgr, cachyos-settings)..." \
             "Installing required packages (sbctl, efibootmgr, cachyos-settings)..."
        sudo pacman -S --needed --noconfirm sbctl efibootmgr cachyos-settings
    fi
else
    info "Instalacja wymaganych pakietów (sbctl, efibootmgr)..." \
         "Installing required packages (sbctl, efibootmgr)..."
    sudo pacman -S --needed --noconfirm sbctl efibootmgr
fi

find_files() {
    { sudo find "$1" -mindepth "$3" -maxdepth "$3" -type f -iname "$2" 2>/dev/null || true; } | sort
}

detect_esp() {
    local p
    if command -v bootctl >/dev/null 2>&1; then
        p=$(sudo bootctl --print-esp-path 2>/dev/null || true)
        if [[ -n "$p" && -d "$p" ]]; then
            sudo ls "$p" >/dev/null 2>&1 || true
            if findmnt -M "$p" -t vfat,msdos -no FSTYPE 2>/dev/null | grep -qxE 'vfat|msdos'; then
                echo "$p"
                return 0
            fi
        fi
    fi
    for p in /boot /boot/efi /efi; do
        [[ -d "$p" ]] || continue
        sudo ls "$p" >/dev/null 2>&1 || true
        if findmnt -M "$p" -t vfat,msdos -no FSTYPE 2>/dev/null | grep -qxE 'vfat|msdos'; then
            echo "$p"
            return 0
        fi
    done
    return 1
}

ESP=$(detect_esp) || die "Nie można wykryć partycji ESP." "Unable to detect the ESP partition."
info "ESP: $ESP" "ESP: $ESP"
if [[ -n "$BOARD_VENDOR" ]]; then
    info "Producent płyty głównej: $BOARD_VENDOR" "Motherboard vendor: $BOARD_VENDOR"
fi

detect_mode() {
    if command -v limine-enroll-config >/dev/null 2>&1 || command -v limine-update >/dev/null 2>&1 \
        || sudo test -f /boot/limine.conf || sudo test -f "$ESP/limine.conf" \
        || [[ -n "$(find_files "$ESP/EFI/limine" '*.efi' 1)" ]] \
        || efibootmgr -v 2>/dev/null | grep -qi 'limine'; then
        echo limine
        return 0
    fi
    if [[ -n "$(find_files "$ESP/EFI/refind" 'refind_x64.efi' 1)" ]] \
        || efibootmgr -v 2>/dev/null | grep -qi 'refind'; then
        echo refind
        return 0
    fi
    if command -v bootctl >/dev/null 2>&1 && sudo bootctl is-installed >/dev/null 2>&1; then
        echo systemd-boot
        return 0
    fi
    if command -v grub-install >/dev/null 2>&1; then
        if [[ -n "$(find_files "$ESP/EFI" grubx64.efi 2)" ]] || efibootmgr -v 2>/dev/null | grep -qi 'grubx64'; then
            echo grub
            return 0
        fi
    fi
    return 1
}

if [[ -z "$MODE" ]]; then
    MODE=$(detect_mode) || die "Nie wykryto Limine, rEFInd, systemd-boot ani GRUB. Użyj --mode=." \
                               "Neither Limine, rEFInd, systemd-boot nor GRUB was detected. Use --mode=."
    info "Wykryty menedżer rozruchu: $MODE" "Detected boot manager: $MODE"
else
    info "Wymuszony menedżer rozruchu: $MODE" "Forced boot manager: $MODE"
fi

read_sbctl_status() {
    SB_STATUS="$(sudo env LC_ALL=C ESP_PATH="$ESP" sbctl status 2>/dev/null || true)"
    IS_INSTALLED=0
    IS_SETUP=0
    IS_SECURE_BOOT=0
    if grep -i 'Installed:' <<< "$SB_STATUS" | grep -qi 'sbctl is installed'; then
        IS_INSTALLED=1
    fi
    if grep -i 'Setup Mode:' <<< "$SB_STATUS" | grep -qi 'enabled'; then
        IS_SETUP=1
    fi
    if grep -i 'Secure Boot:' <<< "$SB_STATUS" | grep -qi 'enabled'; then
        IS_SECURE_BOOT=1
    fi
}

info "Stan początkowy sbctl:" "Initial sbctl status:"
sudo env ESP_PATH="$ESP" sbctl status || true
read_sbctl_status

if grep -i 'Vendor Keys:' <<< "$SB_STATUS" | grep -qE 'builtin-db.*builtin-db'; then
    warn "Wykryto zduplikowane wpisy builtin-db w Vendor Keys! Na płytach ASUS/Gigabyte powoduje to Secure Boot Violation." \
         "Duplicate builtin-db entries detected in Vendor Keys! On ASUS/Gigabyte boards this causes a Secure Boot Violation."
    warn "Wejdź w Setup Mode (usuń klucze w UEFI) i zarejestruj klucze ponownie bez --firmware-builtin." \
         "Re-enter Setup Mode (delete keys in UEFI) and enroll keys again without --firmware-builtin."
fi

sign_if_exists() {
    [[ -n "${1:-}" ]] || return 0
    if sudo test -f "$1"; then
        sudo env ESP_PATH="$ESP" sbctl sign -s "$1"
        SIGNED_COUNT=$((SIGNED_COUNT + 1))
    fi
    return 0
}

sign_bootx64_if_ours() {
    local boot_efi
    local -a boot_files
    mapfile -t boot_files < <(find_files "$ESP/EFI/BOOT" 'bootx64.efi' 1)
    for boot_efi in "${boot_files[@]}"; do
        [[ -n "$boot_efi" ]] || continue
        if sudo grep -aqiE 'GRUB|systemd-boot' "$boot_efi" 2>/dev/null; then
            sign_if_exists "$boot_efi"
        fi
    done
}

configure_limine_config() {
    local limine_defaults="/etc/default/limine"
    local limine_conf=""
    local cand line raw_path rel_path target_file hash new_line

    info "Konfiguracja /etc/default/limine (ENABLE_ENROLL_LIMINE_CONFIG=yes)..." \
         "Configuring /etc/default/limine (ENABLE_ENROLL_LIMINE_CONFIG=yes)..."
    if sudo test -f "$limine_defaults"; then
        if sudo grep -qE '^[[:space:]]*#?[[:space:]]*ENABLE_ENROLL_LIMINE_CONFIG=' "$limine_defaults"; then
            sudo sed -i -E 's|^[[:space:]]*#?[[:space:]]*ENABLE_ENROLL_LIMINE_CONFIG=.*|ENABLE_ENROLL_LIMINE_CONFIG=yes|' "$limine_defaults"
        else
            printf '\nENABLE_ENROLL_LIMINE_CONFIG=yes\n' | sudo tee -a "$limine_defaults" >/dev/null
        fi
    else
        printf 'ENABLE_ENROLL_LIMINE_CONFIG=yes\n' | sudo tee "$limine_defaults" >/dev/null
    fi

    for cand in /boot/limine.conf "$ESP/limine.conf" "$ESP/EFI/limine/limine.conf"; do
        if sudo test -f "$cand"; then
            limine_conf="$cand"
            break
        fi
    done

    if [[ -n "$limine_conf" ]]; then
        line=$(sudo grep -E '^[[:space:]]*wallpaper:[[:space:]]*boot\(\):/' "$limine_conf" | head -n1 || true)
        if [[ -n "$line" ]]; then
            raw_path=$(printf '%s\n' "$line" | sed -E 's|^[[:space:]]*wallpaper:[[:space:]]*boot\(\):/||; s|[[:space:]]+$||')
            rel_path="${raw_path%%#*}"
            target_file=""
            if sudo test -f "/boot/$rel_path"; then
                target_file="/boot/$rel_path"
            elif sudo test -f "$ESP/$rel_path"; then
                target_file="$ESP/$rel_path"
            fi
            if [[ -n "$target_file" ]]; then
                hash=$(sudo b2sum "$target_file" | awk '{print $1}')
                if [[ -n "$hash" ]]; then
                    new_line="wallpaper: boot():/${rel_path}#${hash}"
                    if [[ "$line" != "$new_line" ]]; then
                        info "Aktualizacja sumy BLAKE2B dla tapety Limine ($rel_path) w $limine_conf..." \
                             "Updating BLAKE2B hash for Limine wallpaper ($rel_path) in $limine_conf..."
                        sudo awk -v nl="$new_line" '
                            !done && $0 ~ /^[[:space:]]*wallpaper:[[:space:]]*boot\(\):\// { print nl; done=1; next }
                            { print }
                        ' "$limine_conf" | sudo tee "${limine_conf}.tmp" >/dev/null
                        sudo mv "${limine_conf}.tmp" "$limine_conf"
                    fi
                fi
            else
                warn "Nie znaleziono pliku tapety Limine ($rel_path) - pomijam sumę BLAKE2B." \
                     "Limine wallpaper file ($rel_path) not found - skipping BLAKE2B hash."
            fi
        fi
    fi
}

configure_fwupd() {
    local fwupd_efi="/usr/lib/fwupd/efi/fwupdx64.efi"
    local fwupd_signed="/usr/lib/fwupd/efi/fwupdx64.efi.signed"
    local fwupd_conf="/etc/fwupd/fwupd.conf"

    [[ $WITH_FWUPD -eq 1 ]] || return 0
    sudo test -f "$fwupd_efi" || return 0

    info "Podpisywanie i konfiguracja fwupd dla Secure Boot..." \
         "Signing and configuring fwupd for Secure Boot..."
    sudo env ESP_PATH="$ESP" sbctl sign -s -o "$fwupd_signed" "$fwupd_efi"
    SIGNED_COUNT=$((SIGNED_COUNT + 1))

    if sudo test -f "$fwupd_conf"; then
        if sudo grep -qE '^[[:space:]]*\[uefi_capsule\]' "$fwupd_conf"; then
            if sudo grep -qE '^[[:space:]]*#?[[:space:]]*DisableShimForSecureBoot=' "$fwupd_conf"; then
                sudo sed -i -E 's|^[[:space:]]*#?[[:space:]]*DisableShimForSecureBoot=.*|DisableShimForSecureBoot=true|' "$fwupd_conf"
            else
                sudo awk '
                    /^[[:space:]]*\[uefi_capsule\]/ { print; print "DisableShimForSecureBoot=true"; next }
                    { print }
                ' "$fwupd_conf" | sudo tee "${fwupd_conf}.tmp" >/dev/null
                sudo mv "${fwupd_conf}.tmp" "$fwupd_conf"
            fi
        else
            printf '\n[uefi_capsule]\nDisableShimForSecureBoot=true\n' | sudo tee -a "$fwupd_conf" >/dev/null
        fi
    else
        sudo mkdir -p /etc/fwupd
        printf '[uefi_capsule]\nDisableShimForSecureBoot=true\n' | sudo tee "$fwupd_conf" >/dev/null
    fi
}

run_eac_flow() {
    info "Tryb: Secure Boot + Easy Anti-Cheat (Linux v2)" \
         "Mode: Secure Boot + Easy Anti-Cheat (Linux v2)"

    if [[ ! -e /dev/tpmrm0 && ! -d /sys/class/tpm/tpm0 ]]; then
        warn "Nie wykryto TPM 2.0 - Easy Anti-Cheat wymaga włączonego TPM 2.0 (AMD fTPM / Intel PTT) w UEFI." \
             "TPM 2.0 not detected - Easy Anti-Cheat requires TPM 2.0 (AMD fTPM / Intel PTT) enabled in UEFI."
    fi

    if ! compgen -G "/sys/kernel/iommu_groups/*" >/dev/null 2>&1; then
        warn "Nie wykryto aktywnego IOMMU - Easy Anti-Cheat wymaga włączonego IOMMU (AMD-Vi / Intel VT-d) w UEFI." \
             "Active IOMMU not detected - Easy Anti-Cheat requires IOMMU (AMD-Vi / Intel VT-d) enabled in UEFI."
    fi

    warn "Uwaga: zmiana kluczy Secure Boot zmienia pomiary TPM. Upewnij się, że masz klucz odzyskiwania BitLocker / hasło LUKS." \
         "Note: changing Secure Boot keys alters TPM measurements. Ensure you have your BitLocker recovery key / LUKS passphrase."

    if [[ "$MODE" == "refind" && "$ESP" != "/boot" ]]; then
        warn "Dla rEFInd z Easy Anti-Cheat partycja ESP powinna być zamontowana w /boot (wykryto: $ESP)." \
             "For rEFInd with Easy Anti-Cheat the ESP should be mounted at /boot (detected: $ESP)."
    fi

    if [[ "$MODE" == "grub" ]]; then
        warn "Wsparcie GRUB dla Easy Anti-Cheat jest eksperymentalne (wymaga cachyos-settings >= 1.4.5, bez szyfrowanego /boot)." \
             "GRUB support for Easy Anti-Cheat is experimental (requires cachyos-settings >= 1.4.5, no encrypted /boot)."
        if sudo test -f /etc/default/grub && sudo grep -qE '^[[:space:]]*GRUB_SAVEDEFAULT=true' /etc/default/grub; then
            warn "Wykryto GRUB_SAVEDEFAULT=true: nie wybieraj wpisu 'CachyOS EAC (EFI BootNext)' w menu GRUB, używaj wyłącznie 'sudo eac-setup boot'." \
                 "GRUB_SAVEDEFAULT=true detected: do not select 'CachyOS EAC (EFI BootNext)' in GRUB menu, always use 'sudo eac-setup boot'."
        fi
    fi

    command -v eac-setup >/dev/null 2>&1 || die "Nie znaleziono narzędzia eac-setup. Zaktualizuj pakiet cachyos-settings (>= 1.4.4, dla GRUB >= 1.4.5)." \
                                                "eac-setup tool not found. Update cachyos-settings package (>= 1.4.4, for GRUB >= 1.4.5)."

    if [[ $IS_SETUP -eq 0 && $IS_INSTALLED -eq 0 && $IS_SECURE_BOOT -eq 0 ]]; then
        warn "Firmware nie jest w Setup Mode, a klucze sbctl nie są jeszcze zarejestrowane." \
             "Firmware is not in Setup Mode and sbctl keys are not enrolled yet."
        print_uefi_setup_mode_hints
        warn "Po przełączeniu w Setup Mode uruchom ponownie ten skrypt." \
             "After enabling Setup Mode, run this script again."
        echo
        ask_reboot_and_exit 1
    fi

    if [[ "$MODE" == "limine" ]]; then
        configure_limine_config
    fi

    info "Uruchamianie oficjalnego konfiguratora CachyOS eac-setup..." \
         "Running official CachyOS eac-setup configurator..."
    sudo eac-setup

    configure_fwupd

    echo
    info "Weryfikacja podpisów i statusu:" "Verifying signatures and status:"
    sudo env ESP_PATH="$ESP" sbctl --esp "$ESP" verify || true
    warn "Uwaga: wpisy vmlinuz-linux-cachyos-eac oraz EFI/cachyos-eac/systemd-bootx64.efi jako 'not signed' w sbctl verify są oczekiwane (są podpisane przez CachyOS - NIE podpisuj ich ręcznie)." \
         "Note: vmlinuz-linux-cachyos-eac and EFI/cachyos-eac/systemd-bootx64.efi listed as 'not signed' in sbctl verify are expected (they are signed by CachyOS - do NOT sign them manually)."
    echo
    sudo env ESP_PATH="$ESP" sbctl status || true
    read_sbctl_status

    if command -v eac-status >/dev/null 2>&1; then
        echo
        info "Status Easy Anti-Cheat (eac-status):" "Easy Anti-Cheat status (eac-status):"
        eac-status || true
    fi

    echo
    if [[ $IS_SECURE_BOOT -eq 0 ]]; then
        info "Gotowe. Zrestartuj komputer do UEFI i włącz Secure Boot." \
             "Done. Reboot into UEFI and enable Secure Boot."
        print_uefi_enable_hints
    else
        info "Gotowe. Secure Boot jest już włączony." \
             "Done. Secure Boot is already enabled."
    fi

    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        echo "  Uruchomienie sesji gry z EAC: sudo eac-setup boot"
        echo "  Sprawdzenie po uruchomieniu EAC: eac-status"
    else
        echo "  Boot into EAC gaming session: sudo eac-setup boot"
        echo "  Check after booting EAC: eac-status"
    fi
    if [[ "$MODE" == "limine" || "$MODE" == "grub" ]]; then
        warn "Nie uruchamiaj linux-cachyos-eac bezpośrednio z menu $MODE (nie przejdzie testów EAC) - używaj: sudo eac-setup boot" \
             "Do not boot linux-cachyos-eac directly from the $MODE menu (fails EAC checks) - use: sudo eac-setup boot"
    fi
    echo

    if [[ $IS_SECURE_BOOT -eq 0 ]]; then
        ask_reboot_and_exit 1
    else
        ask_reboot_and_exit 0
    fi
}

configure_grub_standalone() {
    local f grub_efi_path grub_parent
    local -a grub_files kernels

    sudo pacman -S --needed --noconfirm grub

    grub_efi_path=$(sudo find "$ESP/EFI" -mindepth 2 -maxdepth 2 -type f -iname grubx64.efi ! -ipath "$ESP/EFI/BOOT/*" 2>/dev/null | head -n1 || true)
    if [[ -n "$grub_efi_path" ]]; then
        grub_parent="${grub_efi_path%/*}"
        GRUB_ID="${grub_parent##*/}"
    fi

    info "Instalacja GRUB ze wsparciem TPM (ESP: $ESP, ID: $GRUB_ID)..." \
         "Installing GRUB with TPM support (ESP: $ESP, ID: $GRUB_ID)..."
    sudo grub-install --target=x86_64-efi --efi-directory="$ESP" \
        --bootloader-id="$GRUB_ID" --modules="tpm" --disable-shim-lock

    info "Generowanie konfiguracji GRUB..." "Generating GRUB configuration..."
    sudo grub-mkconfig -o /boot/grub/grub.cfg

    if command -v sbctl-batch-sign >/dev/null 2>&1; then
        info "Podpisywanie plików przez sbctl-batch-sign..." "Signing files via sbctl-batch-sign..."
        sudo env ESP_PATH="$ESP" sbctl-batch-sign
    else
        mapfile -t grub_files < <(sudo find "$ESP/EFI" -mindepth 2 -maxdepth 2 -type f -iname grubx64.efi ! -ipath "$ESP/EFI/Microsoft/*" 2>/dev/null | sort -u)
        for f in "${grub_files[@]}"; do
            sign_if_exists "$f"
        done
        sign_bootx64_if_ours
        mapfile -t kernels < <({ find_files "$ESP" 'vmlinuz-*' 1; find_files /boot 'vmlinuz-*' 1; } | { grep -v 'vmlinuz-linux-cachyos-eac$' || true; } | sort -u)
        for f in "${kernels[@]}"; do
            sign_if_exists "$f"
        done
    fi
}

configure_systemd_boot_standalone() {
    local f
    local -a sd_boot_files kernels

    if ! sudo bootctl is-installed >/dev/null 2>&1; then
        info "Instalacja systemd-boot..." "Installing systemd-boot..."
        sudo bootctl install
    fi

    if command -v sbctl-batch-sign >/dev/null 2>&1; then
        info "Podpisywanie plików przez sbctl-batch-sign..." "Signing files via sbctl-batch-sign..."
        sudo env ESP_PATH="$ESP" sbctl-batch-sign
    else
        mapfile -t sd_boot_files < <(find_files "$ESP/EFI/systemd" 'systemd-bootx64.efi' 1)
        for f in "${sd_boot_files[@]}"; do
            sign_if_exists "$f"
        done
        sign_bootx64_if_ours
        mapfile -t kernels < <({ find_files "$ESP" 'vmlinuz-*' 1; find_files /boot 'vmlinuz-*' 1; find_files "$ESP/EFI/Linux" '*.efi' 1; } | { grep -v 'vmlinuz-linux-cachyos-eac$' || true; } | sort -u)
        for f in "${kernels[@]}"; do
            sign_if_exists "$f"
        done
    fi

    if sudo test -f /usr/lib/systemd/boot/efi/systemd-bootx64.efi; then
        info "Podpisywanie pliku źródłowego systemd-boot dla automatycznych aktualizacji..." \
             "Signing systemd-boot source binary for automatic updates..."
        sudo env ESP_PATH="$ESP" sbctl sign -s \
            -o /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
            /usr/lib/systemd/boot/efi/systemd-bootx64.efi
        SIGNED_COUNT=$((SIGNED_COUNT + 1))
    fi

    sudo systemctl enable --now systemd-boot-update.service 2>/dev/null || \
        warn "Nie udało się włączyć systemd-boot-update.service." \
             "Failed to enable systemd-boot-update.service."
}

configure_refind_standalone() {
    local f
    local -a refind_files kernels

    if [[ "$ESP" != "/boot" ]]; then
        warn "CachyOS zaleca montowanie ESP w /boot dla rEFInd (wykryto: $ESP)." \
             "CachyOS recommends mounting ESP at /boot for rEFInd (detected: $ESP)."
    fi

    mapfile -t refind_files < <(find_files "$ESP/EFI/refind" 'refind_x64.efi' 1)
    for f in "${refind_files[@]}"; do
        sign_if_exists "$f"
    done

    mapfile -t kernels < <({ find_files "$ESP" 'vmlinuz-*' 1; find_files /boot 'vmlinuz-*' 1; } | { grep -v 'vmlinuz-linux-cachyos-eac$' || true; } | sort -u)
    for f in "${kernels[@]}"; do
        sign_if_exists "$f"
    done
}

configure_limine_standalone() {
    configure_limine_config

    command -v limine-enroll-config >/dev/null 2>&1 || die "Brak polecenia limine-enroll-config." "limine-enroll-config command not found."
    command -v limine-update >/dev/null 2>&1 || die "Brak polecenia limine-update." "limine-update command not found."

    info "Rejestracja sumy kontrolnej konfiguracji i podpisywanie Limine..." \
         "Enrolling config checksum and signing Limine..."
    sudo limine-enroll-config
    sudo limine-update
    SIGNED_COUNT=$((SIGNED_COUNT + 1))
}

run_standalone_secureboot_flow() {
    local -a enroll_args=() fallback_args=()
    local use_builtin=0 a

    info "Tryb: Secure Boot (bez Easy Anti-Cheat)" \
         "Mode: Secure Boot (without Easy Anti-Cheat)"

    if sudo test -f /var/lib/sbctl/keys/db/db.key || sudo test -f /usr/share/secureboot/keys/db/db.key; then
        info "Klucze sbctl już istnieją." "sbctl keys already exist."
    else
        info "Tworzenie kluczy Secure Boot..." "Creating Secure Boot keys..."
        sudo env ESP_PATH="$ESP" sbctl create-keys
    fi

    case "$MODE" in
        limine)       configure_limine_standalone ;;
        systemd-boot) configure_systemd_boot_standalone ;;
        refind)       configure_refind_standalone ;;
        grub)         configure_grub_standalone ;;
    esac

    configure_fwupd

    if (( SIGNED_COUNT == 0 )) && ! sudo env ESP_PATH="$ESP" sbctl list-files 2>/dev/null | grep -q '/'; then
        die "Nie znaleziono żadnych plików EFI ani jąder do podpisania - przerywam przed rejestracją kluczy." \
            "No EFI binaries or kernels found to sign - aborting before enrolling keys."
    fi

    if [[ $USE_MICROSOFT -eq 1 ]]; then
        enroll_args+=(--microsoft)
    fi

    case "$FIRMWARE_BUILTIN" in
        yes)
            use_builtin=1
            ;;
        no)
            use_builtin=0
            ;;
        auto)
            if [[ $IS_ASUS -eq 1 || $IS_GIGABYTE -eq 1 ]]; then
                use_builtin=0
                warn "Wykryto płytę główną ASUS/Gigabyte - pomijam --firmware-builtin, aby uniknąć błędu Secure Boot Violation." \
                     "ASUS/Gigabyte motherboard detected - omitting --firmware-builtin to avoid Secure Boot Violation."
            else
                use_builtin=1
            fi
            ;;
    esac

    if [[ $use_builtin -eq 1 ]]; then
        enroll_args+=(--firmware-builtin)
    fi

    if [[ $IS_SETUP -eq 1 ]]; then
        info "Setup Mode aktywny - rejestracja kluczy (${enroll_args[*]:-bez dodatkowych flag})..." \
             "Setup Mode is active - enrolling keys (${enroll_args[*]:-no extra flags})..."
        if ! sudo env ESP_PATH="$ESP" sbctl enroll-keys "${enroll_args[@]}"; then
            if [[ $use_builtin -eq 1 ]]; then
                warn "Firmware nie obsługuje --firmware-builtin - ponawiam rejestrację bez tej flagi..." \
                     "Firmware does not support --firmware-builtin - retrying without it..."
                for a in "${enroll_args[@]}"; do
                    [[ "$a" == "--firmware-builtin" ]] || fallback_args+=("$a")
                done
                sudo env ESP_PATH="$ESP" sbctl enroll-keys "${fallback_args[@]}"
            else
                die "Nie udało się zarejestrować kluczy Secure Boot." "Failed to enroll Secure Boot keys."
            fi
        fi
    elif [[ $IS_SECURE_BOOT -eq 1 ]]; then
        info "Secure Boot jest już włączony - pomijam rejestrację kluczy." \
             "Secure Boot is already enabled - skipping key enrollment."
    elif [[ $IS_INSTALLED -eq 1 ]]; then
        info "Klucze sbctl są już zarejestrowane - pomijam ponowną rejestrację." \
             "sbctl keys are already enrolled - skipping re-enrollment."
    else
        warn "Firmware nie jest w Setup Mode - klucze nie zostały zarejestrowane." \
             "Firmware is not in Setup Mode - keys have not been enrolled."
        print_uefi_setup_mode_hints
        if (( ${#enroll_args[@]} > 0 )); then
            warn "Po włączeniu Setup Mode uruchom ponownie ten skrypt lub wykonaj: sudo sbctl enroll-keys ${enroll_args[*]}" \
                 "After enabling Setup Mode run this script again or execute: sudo sbctl enroll-keys ${enroll_args[*]}"
        else
            warn "Po włączeniu Setup Mode uruchom ponownie ten skrypt lub wykonaj: sudo sbctl enroll-keys" \
                 "After enabling Setup Mode run this script again or execute: sudo sbctl enroll-keys"
        fi
    fi

    if [[ "$MODE" == "refind" ]]; then
        warn "rEFInd: po ręcznym uruchomieniu refind-install wykonaj 'sudo sbctl sign-all'." \
             "rEFInd: after running refind-install manually, execute 'sudo sbctl sign-all'."
    elif [[ "$MODE" == "grub" ]]; then
        warn "GRUB: po aktualizacji pakietu grub uruchom ponownie ten skrypt lub wykonaj grub-install oraz sbctl sign-all." \
             "GRUB: after updating the grub package, run this script again or run grub-install and sbctl sign-all."
    fi

    echo
    info "Weryfikacja podpisów:" "Verifying signatures:"
    sudo env ESP_PATH="$ESP" sbctl --esp "$ESP" verify || true
    echo
    sudo env ESP_PATH="$ESP" sbctl status || true
    read_sbctl_status
    echo

    if [[ $IS_SECURE_BOOT -eq 0 ]]; then
        if [[ $IS_INSTALLED -eq 1 ]]; then
            info "Gotowe. Zrestartuj komputer do UEFI i włącz Secure Boot." \
                 "Done. Reboot into UEFI and enable Secure Boot."
            print_uefi_enable_hints
        else
            info "Klucze nie zostały jeszcze zarejestrowane. Zrestartuj komputer do UEFI, włącz Setup Mode i uruchom skrypt ponownie." \
                 "Keys have not been enrolled yet. Reboot into UEFI, enable Setup Mode and run this script again."
        fi
    else
        info "Gotowe. Secure Boot jest włączony." "Done. Secure Boot is enabled."
    fi

    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        echo "  Sprawdzenie po starcie: sudo sbctl status && bootctl"
        echo "  Odzyskiwanie: wyłącz Secure Boot w UEFI."
    else
        echo "  Check after boot: sudo sbctl status && bootctl"
        echo "  Recovery: disable Secure Boot in UEFI."
    fi
    echo

    if [[ $IS_SECURE_BOOT -eq 0 ]]; then
        ask_reboot_and_exit 1
    else
        ask_reboot_and_exit 0
    fi
}

if [[ $WITH_EAC -eq 1 ]]; then
    run_eac_flow
else
    run_standalone_secureboot_flow
fi