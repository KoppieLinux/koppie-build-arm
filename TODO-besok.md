# TODO Koppie Linux ARM — status

**Status: profile SELESAI diadaptasi. Siap `./build.sh`.**

## Yang sudah beres (jangan diulang)

### Repositori & paket
1. **Rootfs = Arch Linux Ports** (drzee.net), **bukan** ALARM — `[forge]` +
   `[core]` + `[extra]`, Server langsung (tanpa `Include mirrorlist`)
2. **CI `build-aarch64.yml` SUKSES** (run `50748455935`): `calamares 3.4.2-2`
   + `yay 13.1.0-1` aarch64 ter-build, ter-push, index di-regen
3. **Index `aarch64/` = 15 paket**, `koppie.db`/`koppie.files` ditulis sebagai
   file asli (bukan symlink — raw.githubusercontent tidak ikut symlink)
4. **`koppie-archiso-hookfix` 1.0.0-4**: path kernel arch-agnostic (glob
   `vmlinuz-linux*`), PKGBUILD direkonstruksi di
   `koppie-repo/pkg-sources/koppie-archiso-hookfix/`
5. **9 paket `arch=('any')`** disalin dari `x86_64/` (tela, neofetch, koppie-*)

### Profile `koppielinux-arm/`
6. `packages.aarch64` — 121 paket, sorted `LC_ALL=C`, tanpa komentar.
   Drops: `amd-ucode`, `intel-ucode`, `memtest86+`, `memtest86+-efi`,
   `syslinux`, `stubble`. Kernel: `linux` + `linux-headers` + `linux-dtbs`
7. `profiledef.sh` — `arch="aarch64"`, `bootmodes=('uefi.systemd-boot')`,
   `kernel_params_aarch64`
8. `airootfs/etc/pacman.conf` — **Server langsung** ke drzee + koppie/aarch64
   (bukan `Include mirrorlist`: mirror resmi Arch cuma ada `x86_64`, dan
   bootstrap tarball tidak menyertakan mirrorlist sama sekali)
9. `airootfs/root/syncdb/` — **diganti DB aarch64** (`core.db` 60 KB,
   `extra.db` 3.8 MB dari drzee; `koppie.db` dari repo aarch64)
10. `customize_airootfs.sh` **section 8c**: patch path calamares
    `x86_64`→`aarch64`, `vmlinuz-linux-lts`→`vmlinuz-linux`,
    `packages.x86_64`→`packages.aarch64`, + guard keras (build FATAL kalau
    masih ada sisa)
    - Alasan di script dan bukan di `airootfs/`: `_make_custom_airootfs`
      jalan SEBELUM `_make_packages` (mkarchiso 1861 vs 1862) -> file
      `airootfs/` ketimpa pacman
11. `syslinux/` + `packages.x86_64` **dihapus** (BIOS x86, bootmodes UEFI-only)
12. `efiboot/` — 2 entry saja (01-archiso-linux, 02-archiso-speech),
    memtest dihapus, kernel `vmlinuz-linux`
13. `verify-iso.sh` — `BOOTAA64.EFI`, path `koppie/aarch64/`, cek biner
    ARM64 (`file` kernel + `readelf` rootfs), cek substitusi `%ARCH%`
14. `README.md` ditulis ulang untuk ARM

### Sudah diverifikasi
- Simulasi section 8c terhadap 3 file calamares asli -> bersih, `bash -n` OK
- Hookfix v3: run 1/2/3 idempoten (1 blok), upgrade dari v2 bersih
- `mkinitcpio` hook `microcode` di aarch64 -> warning + return (tidak error)
- `grub_cpu` check sudah punya case `arm64`→`aa64`

## BELUM / nanti
1. **Build ISO ARM** — `cd ~/Projects/koppielinux-arm && ./build.sh`
   (expect gagal pertama kali; monitor log)
2. Cek ukuran ISO < 2147483648 bytes
3. QEMU test (user yang jalanin, assistant kasih command):
   `qemu-system-aarch64 -machine virt -cpu max -m 4G -smp 2 -bios /usr/share/edk2/aarch64/QEMU_EFI.fd -cdrom ~/build/iso-arm/koppie-*.iso -display gtk`
4. Test live: `pacman -S koppie-software-centre` tanpa `-Syy`, neofetch,
   Ctrl+Shift+Esc, Calamares languages
5. Upload ke GitHub Releases
6. `stubble` — sengaja TIDAK dipakai (`_make_stubble_efi` hard-error kalau
   `dtb/qcom/` hilang, tidak bisa diverifikasi tanpa `linux-dtbs`).
   Efek: `use_stubble=0` + warning saja (aman). Kalau mau DTB merge,
   tambah `stubble` ke `packages.aarch64` tapi siap-siap debug.
7. `spectacle` — belum (butuh 107 MiB vs 39.8 MiB headroom; lever =
   `libreoffice-still`)
8. Deferred: nama paket update-centre, udisks/tmpfiles writable-USB rules

## Keputusan user
- `base-devel` + `yay` **DIPERTAHANKAN** (AUR jalan full)
- Repo ARM = **Arch Linux Ports**, bukan ALARM
- Folder: **`koppielinux-arm`**
- Boot: **UEFI only** (syslinux/BIOS dilepas)
