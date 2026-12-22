#!/bin/bash
# verify-iso.sh — Verify Koppie Linux ISO integrity byte-per-byte before flashing.
# Usage: ./verify-iso.sh [path-to-iso]
# Exits non-zero if any essential check fails.

set -uo pipefail

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; CYN=$'\e[36m'; RST=$'\e[0m'
PASS=0; FAIL=0; WARN=0
ok()   { echo "${GRN}[OK]  ${RST} $1"; PASS=$((PASS+1)); }
bad()  { echo "${RED}[FAIL]${RST} $1"; FAIL=$((FAIL+1)); }
warn() { echo "${YLW}[WARN]${RST} $1"; WARN=$((WARN+1)); }
hdr()  { echo; echo "${CYN}=== $1 ===${RST}"; }

ISO="${1:-}"
if [ -z "$ISO" ]; then
    ISO=$(ls -t out/*.iso "$HOME"/build/iso-arm/*.iso 2>/dev/null | head -1)
fi
if [ -z "$ISO" ] || [ ! -f "$ISO" ]; then
    echo "${RED}ISO file not found. Usage: $0 <path.iso>${RST}"; exit 2
fi

PROFILE="${PROFILE:-profiledef.sh}"
if [ -f "$PROFILE" ]; then
    INSTALL_DIR=$(sed -n 's/^install_dir="\([^"]*\)".*/\1/p' "$PROFILE" | head -1)
fi
INSTALL_DIR="${INSTALL_DIR:-koppie}"

# Arsitektur target: diambil dari profiledef.sh (arch="aarch64").
# Dipakai buat path boot: /koppie/aarch64/{vmlinuz,airootfs.sfs}
TARGET_ARCH="aarch64"
if [ -f "$PROFILE" ]; then
    _pa=$(sed -n 's/^arch="\([^"]*\)".*/\1/p' "$PROFILE" | head -1)
    [ -n "$_pa" ] && TARGET_ARCH="$_pa"
fi

# Nama file bootloader EFI mengikuti uefi_arch[] di mkarchiso:
#   x86_64 -> BOOTx64.EFI , aarch64 -> BOOTAA64.EFI
case "$TARGET_ARCH" in
    aarch64) EFI_BOOT="BOOTAA64.EFI" ;;
    *)       EFI_BOOT="BOOTx64.EFI" ;;
esac

# Kernel: x86_64 pakai linux-lts (vmlinuz-linux-lts), ARM pakai kernel
# utama Arch Ports (vmlinuz-linux) karena package linux-lts tidak ada di aarch64.
if [ "$TARGET_ARCH" = "aarch64" ]; then
    KERNEL_IMG="vmlinuz-linux"
    INITRD_IMG="initramfs-linux.img"
else
    KERNEL_IMG="vmlinuz-linux-lts"
    INITRD_IMG="initramfs-linux-lts.img"
fi

mkdir -p /tmp/koppie
MNT=$(mktemp -d /tmp/koppie/isomnt.XXXXXX)
SQROOT=""
cleanup() {
    [ -n "$SQROOT" ] && [ -d "$SQROOT" ] && sudo umount "$SQROOT" 2>/dev/null && rm -rf "$SQROOT"
    [ -d "$MNT" ] && sudo umount "$MNT" 2>/dev/null && rmdir "$MNT" 2>/dev/null
    rm -rf /tmp/koppie/isocheck.* 2>/dev/null || true
}
trap cleanup EXIT

hdr "1. ISO File Structure & Size"
ISOSIZE=$(stat -c %s "$ISO" 2>/dev/null || stat -f %z "$ISO")
echo "  ISO path : $ISO"
echo "  ISO size : $ISOSIZE bytes ($(numfmt --to=iec-i --suffix=B "$ISOSIZE" 2>/dev/null || echo "$((ISOSIZE/1024/1024)) MiB"))"
if [ "$ISOSIZE" -lt 500000000 ]; then
    bad "ISO is under 500MB (likely incomplete build)"
elif [ "$ISOSIZE" -gt 2147483648 ]; then
    bad "ISO exceeds 2147483648 bytes - GITHUB RELEASES HARD LIMIT (2 GiB)"
elif [ "$ISOSIZE" -gt 4500000000 ]; then
    warn "ISO exceeds 4.5GB (won't fit on standard 4GB media)"
else
    ok "ISO size is valid for standard USB media"
fi

hdr "2. Mounting ISO File"
if sudo mount -o loop,ro "$ISO" "$MNT" 2>/dev/null; then
    ok "Successfully mounted ISO to $MNT"

    hdr "3. Bootloader Verification"
    echo "  target arch : $TARGET_ARCH"
    if [ -f "$MNT/EFI/BOOT/$EFI_BOOT" ]; then
        ok "UEFI bootloader present: /EFI/BOOT/$EFI_BOOT"
    else
        bad "Missing UEFI bootloader: /EFI/BOOT/$EFI_BOOT"
    fi

    # Boot entry systemd-boot: pastikan %ARCH% ter-substitusi dengan benar
    # (kalau gagal, path jadi "/%INSTALL_DIR%/boot/%ARCH%/..." literal -> boot mati)
    ENTRY="$MNT/loader/entries/01-archiso-linux.conf"
    if [ -f "$ENTRY" ]; then
        if grep -q "boot/$TARGET_ARCH/$KERNEL_IMG" "$ENTRY" && \
           ! grep -q '%ARCH%\|%INSTALL_DIR%' "$ENTRY"; then
            ok "Boot entry points to boot/$TARGET_ARCH/$KERNEL_IMG"
        else
            bad "Boot entry has wrong kernel path (see $ENTRY)"
            sed 's/^/         /' "$ENTRY"
        fi
    else
        bad "Boot entry missing: /loader/entries/01-archiso-linux.conf"
    fi

    if [ -f "$MNT/$INSTALL_DIR/boot/$TARGET_ARCH/$KERNEL_IMG" ]; then
        ok "Kernel image present: $INSTALL_DIR/boot/$TARGET_ARCH/$KERNEL_IMG"
    else
        bad "Missing kernel image: $INSTALL_DIR/boot/$TARGET_ARCH/$KERNEL_IMG"
    fi

    if [ -f "$MNT/$INSTALL_DIR/boot/$TARGET_ARCH/$INITRD_IMG" ]; then
        ok "Initramfs present: $INSTALL_DIR/boot/$TARGET_ARCH/$INITRD_IMG"
    else
        bad "Missing initramfs: $INSTALL_DIR/boot/$TARGET_ARCH/$INITRD_IMG"
    fi

    # Pastikan kernel-nya BENAR-BENAR biner target, bukan ketuker arch.
    # `file` baca header boot: ARM64 -> "Linux kernel ARM64 boot executable".
    if command -v file >/dev/null 2>&1; then
        ktype=$(file -b "$MNT/$INSTALL_DIR/boot/$TARGET_ARCH/$KERNEL_IMG" 2>/dev/null || true)
        echo "  kernel type : ${ktype:-unknown}"
        case "$TARGET_ARCH" in
            aarch64)
                if echo "$ktype" | grep -qi 'ARM64\|aarch64'; then
                    ok "Kernel binary is ARM64 (aarch64)"
                else
                    bad "Kernel binary is NOT ARM64: $ktype"
                fi
                ;;
        esac
    else
        warn "'file' not available - kernel architecture not verified"
    fi

    hdr "4. SquashFS Integrity"
    SFS="$MNT/$INSTALL_DIR/$TARGET_ARCH/airootfs.sfs"
    if [ -f "$SFS" ]; then
        ok "airootfs.sfs exists"
        SQROOT=$(mktemp -d /tmp/koppie/sqroot.XXXXXX)
        if sudo mount -t squashfs -o ro,loop "$SFS" "$SQROOT" 2>/dev/null; then
            ok "airootfs.sfs successfully mounted"

            hdr "5. System Configurations & Packages"

            # Pastikan isi rootfs = biner target (aarch64), bukan x86_64.
            # Kalau arch profiledef salah / pacman resolve salah repo, ISO ini
            # gagal boot di perangkat ARM dengan "exec format error".
            if command -v readelf >/dev/null 2>&1; then
                for probe in usr/bin/bash usr/bin/pacman usr/bin/sddm; do
                    [ -e "$SQROOT/$probe" ] || continue
                    pa=$(readelf -h "$SQROOT/$probe" 2>/dev/null | sed -n 's/.*Machine:[[:space:]]*//p')
                    echo "  $probe -> ${pa:-?}"
                    case "$TARGET_ARCH" in
                        aarch64)
                            if echo "$pa" | grep -qi 'AArch64'; then
                                ok "$probe is AArch64"
                            else
                                bad "$probe is NOT AArch64: ${pa:-unreadable}"
                            fi
                            ;;
                    esac
                    break
                done
            else
                warn "'readelf' not available - rootfs architecture not verified"
            fi

            # Verify os-prober
            if [ -x "$SQROOT/usr/bin/os-prober" ]; then
                ok "os-prober is installed (multi-boot support ready)"
            else
                bad "os-prober not found in root filesystem"
            fi

            # Verify Calamares installer
            if [ -f "$SQROOT/etc/calamares/settings.conf" ]; then
                ok "Calamares configuration found"
            else
                bad "Calamares configuration missing"
            fi

            # Verify sudo wheel: user hasil install (group wheel) harus bisa sudo.
            # Default bawaan paket sudo Arch itu "# %wheel ALL=(ALL:ALL) ALL"
            # (di-comment) -> tanpa file ini user gak bisa sudo sama sekali.
            # Semua akses pakai sudo: file ini 440 root:root, jadi grep/stat
            # biasa bakal "Permission denied" -> dianggap rule gak aktif (false FAIL).
            WHEEL="$SQROOT/etc/sudoers.d/10-wheel"
            if [ ! -f "$WHEEL" ]; then
                bad "sudoers.d/10-wheel missing (installed user cannot sudo)"
            elif ! sudo grep -q '^%wheel ALL=(ALL:ALL) ALL' "$WHEEL" 2>/dev/null; then
                bad "sudoers.d/10-wheel lacks active %wheel rule"
            else
                wmode=$(sudo stat -c '%a' "$WHEEL" 2>/dev/null)
                if [ "$wmode" = "440" ] || [ "$wmode" = "0440" ]; then
                    ok "Installed user auto-sudo via wheel (10-wheel, mode $wmode)"
                else
                    bad "sudoers.d/10-wheel mode is $wmode (sudo requires 440)"
                fi
            fi

            # Verify offline pacman database backup
if [ -d "$SQROOT/var/cache/pacman/pkg" ]; then
                ok "Offline pacman sync cache available (offline package management ready)"
            else
                bad "Offline pacman sync cache missing"
            fi

            # Verify no lock file leftover
            if [ -f "$SQROOT/var/lib/pacman/db.lck" ]; then
                bad "Leftover db.lck found in filesystem (will block pacman)"
            else
                ok "No leftover db.lck in filesystem"
            fi

            # Verify default wallpaper
            if [ -f "$SQROOT/usr/share/wallpapers/koppie/wallpaper.png" ]; then
                ok "Default Koppie dark wallpaper is present"
            else
                bad "Default Koppie dark wallpaper is missing"
            fi

            # Verify rolling release os-release
            if [ -f "$SQROOT/etc/os-release" ]; then
                if grep -q '^BUILD_ID=rolling' "$SQROOT/etc/os-release"; then
                    ok "os-release identified as rolling release (no static version tags)"
                else
                    warn "os-release might still have static version identifiers"
                fi
            fi

            # Koppie rolling release: branding Calamares TIDAK boleh bawa angka
            # versi palsu. Sumbernya branding.desc -- kalau "1.0" balikan, teks
            # welcome ("Welcome to ... Koppie Linux 1.0") dan ringkasan install
            # ("installing Koppie 1.0") langsung kelihatan oleh user.
            BRAND="$SQROOT/etc/calamares/branding/koppie/branding.desc"
            if sudo test -f "$BRAND"; then
                if sudo grep -qE '^[[:space:]]*versionedName:[[:space:]]+Koppie Linux[[:space:]]*$' "$BRAND" && \
                   ! sudo grep -qE '^[[:space:]]*(version|shortVersion|versionedName|shortVersionedName):.*[0-9]+\.[0-9]+' "$BRAND"; then
                    ok "Calamares branding is versionless (rolling release, no fake '1.0')"
                else
                    bad "Calamares branding still ships a version number - welcome page will say 'Koppie Linux 1.0'"
                fi
            else
                bad "Calamares branding.desc missing"
            fi

            # --- Koppie live-session fixes ---
            if [ -x "$SQROOT/usr/local/bin/koppie-calamares" ]; then
                ok "Calamares Wayland wrapper present and executable"
            else
                bad "koppie-calamares wrapper missing or NOT executable (pkexec cannot launch it)"
            fi

            if [ -f "$SQROOT/usr/share/polkit-1/actions/koppie-calamares.policy" ]; then
                ok "Calamares polkit policy present (passwordless launch in live)"
            else
                bad "koppie-calamares polkit policy missing"
            fi

            if [ -f "$SQROOT/usr/share/aurorae/themes/Orchis-dark/Orchis-darkrc" ]; then
                ok "Aurorae Orchis-dark decoration theme present"
            else
                bad "Aurorae Orchis-dark theme missing (titlebar buttons will break)"
            fi

            if [ -f "$SQROOT/usr/lib/qt6/plugins/plasma/applets/org.kde.plasma.weather.so" ]; then
                ok "Weather applet plugin (kdeplasma-addons) present"
            else
                bad "Weather applet plugin missing (kdeplasma-addons not installed)"
            fi

            # calamares WAJIB di-link lawan kpmcore yang dikirim image.
            # Dulu ada symlink palsu libkpmcore.so.13 -> .14 buat menjembatani
            # SONAME yang naik (13 -> 14). Itu memaksa binary lama jalan lawan
            # ABI baru -> segfault di dalam libkpmcore waktu halaman partisi
            # disiapkan (dmesg: "segfault at 1 ... libkpmcore.so.26.12.0",
            # exit 139). calamares 3.4.2-3 kini NEEDED .14, jadi symlink itu
            # harus TIDAK ADA.
            if sudo test -L "$SQROOT/usr/lib/libkpmcore.so.13" || \
               sudo test -e "$SQROOT/usr/lib/libkpmcore.so.13"; then
                bad "stale libkpmcore.so.13 compat symlink present (ABI mismatch -> segfault)"
            else
                ok "no stale libkpmcore.so.13 compat symlink"
            fi

            kpm_needed=$(readelf -d "$SQROOT/usr/lib/libcalamares.so.3.4" 2>/dev/null \
                | sed -n 's/.*NEEDED.*\[\(libkpmcore[^]]*\)\]/\1/p')
            if [ "$kpm_needed" = "libkpmcore.so.14" ]; then
                ok "libcalamares NEEDED $kpm_needed (matches shipped kpmcore)"
            else
                bad "libcalamares NEEDED '${kpm_needed:-none}' != libkpmcore.so.14 (ABI mismatch)"
            fi

            # Audit: semua NEEDED dari biner & lib utama calamares harus ada di image
            # (tangkap kelas bug yang sama: paket ke-build lawan dep versi lama).
            cal_neede_bad=0
            for elf in "$SQROOT/usr/bin/calamares" "$SQROOT"/usr/lib/libcalamares.so.3.4 "$SQROOT"/usr/lib/libcalamaresui.so.3.4; do
                [ -e "$elf" ] || continue
                while IFS= read -r dep; do
                    if ! sudo test -e "$SQROOT/usr/lib/$dep" && \
                       ! sudo test -e "$SQROOT/usr/lib64/$dep" && \
                       ! sudo test -e "$SQROOT/lib/$dep"; then
                        bad "Missing shared lib '$dep' needed by ${elf##*/}"
                        cal_neede_bad=$((cal_neede_bad+1))
                    fi
                done < <(readelf -d "$elf" 2>/dev/null | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p')
            done
            if [ "$cal_neede_bad" -eq 0 ]; then
                ok "All calamares shared-library deps resolve in image"
            fi

            if [ -f "$SQROOT/usr/share/plasma/desktoptheme/Orchis-dark/metadata.desktop" ]; then
                ok "Plasma desktop theme Orchis-dark present (translucent panel)"
            else
                bad "Plasma desktop theme Orchis-dark missing"
            fi

            if grep -q 'activityId=3f9bd408' "$SQROOT/etc/skel/.config/plasma-org.kde.plasma.desktop-appletsrc" 2>/dev/null; then
                bad "Stale activityId in skel appletsrc (wallpaper falls back to KDE default)"
            else
                ok "Skel appletsrc free of stale activityId (wallpaper fix intact)"
            fi

            # archiso copies airootfs with --no-preserve=mode, so EVERY executable
            # in the profile must be listed in profiledef.sh file_permissions.
            if [ -f "$PROFILE" ]; then
                perm_bad=0; perm_total=0
                while IFS= read -r entry; do
                    fp=$(sed -n 's/.*\["\([^"]*\)"\].*/\1/p' <<<"$entry")
                    fm=$(sed -n 's/.*:\([0-7][0-7]*\)"[[:space:]]*$/\1/p' <<<"$entry")
                    [ -n "$fp" ] && [ -n "$fm" ] || continue
                    perm_total=$((perm_total+1))
                    # sudo needed: some paths (e.g. /root, 0750) are not
                    # traversable by the unprivileged user running this script
                    if ! sudo test -e "$SQROOT$fp" 2>/dev/null; then
                        bad "file_permissions path missing in image: $fp"
                        perm_bad=$((perm_bad+1))
                    else
                        am=$(sudo stat -c %a "$SQROOT$fp" 2>/dev/null)
                        if [ "$am" != "$fm" ]; then
                            bad "mode mismatch: $fp is $am, profiledef wants $fm"
                            perm_bad=$((perm_bad+1))
                        fi
                    fi
                done < <(grep -E '^[[:space:]]*\["/' "$PROFILE")
                if [ "$perm_bad" -eq 0 ] && [ "$perm_total" -gt 0 ]; then
                    ok "All $perm_total file_permissions entries honored in image"
                fi
            fi

            sudo umount "$SQROOT" 2>/dev/null
            rmdir "$SQROOT" 2>/dev/null
            SQROOT=""
        else
            bad "Failed to mount airootfs.sfs"
        fi
    else
        bad "airootfs.sfs not found in ISO"
    fi

    sudo umount "$MNT" 2>/dev/null
    rmdir "$MNT" 2>/dev/null
    MNT=""
else
    bad "Failed to mount ISO"
fi

SHA512=$(sha512sum "$ISO" | awk '{print $1}')

echo
echo "================ SUMMARY ================"
echo " ISO    : $(basename "$ISO")"
echo " OK     : $PASS"
echo " FAIL   : $FAIL"
echo " WARN   : $WARN"
echo " SHA512 : $SHA512"
echo " SIZE   : $ISOSIZE bytes"
echo "========================================="

if [ "$FAIL" -eq 0 ]; then
    echo -e "${GRN}>>> ISO PASSED VERIFICATION — Ready for USB flashing! <<<${RST}"
    exit 0
else
    echo -e "${RED}>>> ISO FAILED VERIFICATION — Please review errors above. <<<${RST}"
    exit 1
fi
