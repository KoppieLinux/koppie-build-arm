# Koppie Linux ARM — ISO Build Profile

The official **archiso** profile for building the **Koppie Linux ARM (aarch64)**
ISO: Arch Linux base (Arch Linux Ports), KDE Plasma desktop (themed), and an
offline **Calamares** installer.

* **Kernel:** `linux` (mainline — `linux-lts` does not exist for aarch64)
* **Boot:** **UEFI only** via systemd-boot (no BIOS/legacy — ARM has no BIOS)
* **Repositories:** [Arch Linux Ports](https://arch-linux-repo.drzee.net)
  (rebuilds upstream Arch PKGBUILDs for aarch64), **not** Arch Linux ARM/ALARM
* **Live user:** `live` (autologin through SDDM), root shell on `tty2`
* **Languages:** English (US/UK), Indonesian, Russian (Cyrillic), Arabic
  (Hijaiyah) — English US is the primary locale
* **Size budget:** must stay **under 2 147 483 648 bytes (2 GiB)** — GitHub
  Releases hard limit
* **Hardware:** ARMv8.2+ and UEFI firmware required (won't run on RPi 4 /
  Cortex-A53, and won't legacy-boot)

---

## 1. Prerequisites

An **Arch Linux (or Arch-based) x86_64** host with `sudo` (we cross-build —
`qemu-user-static` executes the aarch64 binaries inside the build chroot):

```bash
sudo pacman -Syu --needed archiso base-devel git qemu-user-static systemd-ukify
sudo systemctl restart systemd-binfmt   # register aarch64 binfmt handler
```

* ~**15 GB** free disk (work dir + packages + ISO)
* Internet on the first build (≈2 GB of packages)
* `build.sh` installs/verifies `qemu-user-static` + `systemd-ukify` itself and
  fails fast if the aarch64 binfmt handler is missing

---

## 2. Get the build

```bash
mkdir -p ~/Projects
git clone <this-repo> ~/Projects/koppielinux-arm
cd ~/Projects/koppielinux-arm
```

---

## 3. Repositories it needs

**Nothing to set up by hand.** The profile ships its own `pacman.conf`, and
`mkarchiso` uses it for the build (the host's `/etc/pacman.conf` is never
touched):

| Repo | Provides | Server |
|---|---|---|
| `forge` | `linux`, `linux-dtbs` (kernel + devicetree) | `https://arch-linux-repo.drzee.net/arch/$repo/os/$arch` |
| `core`, `extra` | normal Arch packages | same as above |
| **`koppie`** | `calamares`, `calamares-config-koppie`, `yay`, `tela-icon-theme`, `bibata-cursor-theme`, `neofetch`, `koppie-*` apps, … | `https://raw.githubusercontent.com/KoppieLinux/koppie-repo/master/aarch64` |

Key facts:

* **`Architecture = aarch64`** is set explicitly in `pacman.conf` — with
  `auto` on an x86_64 host, `$arch` would resolve to `x86_64` and every URL
  would 404.
* **No `Include = mirrorlist`** — official Arch mirrors only serve
  `core/os/x86_64`. Direct `Server =` lines are deterministic.
* The **`[forge]` repo is mandatory**: it carries the `linux` kernel and
  `linux-dtbs` for aarch64. Without it the kernel is not found.
* Packages are signed by the Arch Linux Ports key (`np <key@drzee.net>`), not
  by an official Arch packager.

Custom package **sources** (PKGBUILDs) live in
[`KoppieLinux/koppie-repo`](https://github.com/KoppieLinux/koppie-repo) —
its `build-aarch64.yml` workflow builds `calamares` + `yay` for aarch64 in an
Arch Linux Ports chroot on an arm64 runner.

---

## 4. Build

```bash
./build.sh
```

The script escalates to `sudo` by itself, installs/verifies qemu-user-static +
binfmt + systemd-ukify, wipes any stale work directory, and tees the full log.

| What | Where |
|---|---|
| ISO | `~/build/iso-arm/koppie-YYYY.MM.DD-aarch64.iso` |
| Log | `~/build/logs/build-arm-YYYYMMDD-HHMMSS.log` |
| Work dir | `~/build/koppie-arm-work/` (deleted on every run) |

Cross-building under qemu emulation is **slower than native** — expect the
pacstrap + mkinitcpio steps to take noticeably longer than the x86_64 build.

---

## 5. Verify the ISO

```bash
./verify-iso.sh                 # picks the newest ARM ISO automatically
./verify-iso.sh path/to/koppie-*.iso
```

Checks: `BOOTAA64.EFI` present, kernel/initramfs under
`koppie/aarch64/`, **kernel binary is actually ARM64** (`file`), **rootfs
binaries are AArch64** (`readelf`), boot entry substitution
(`%ARCH%` → `aarch64`), the `koppie/aarch64/airootfs.sfs` payload, Calamares
config paths, sudoers wheel rule, and **fails if the ISO is over the 2 GiB
GitHub limit**.

---

## 6. Test it

**Quick boot test (UEFI, no install):** `qemu-system-aarch64` + EDK2 firmware
(`edk2-aarch64` package provides `QEMU_EFI.fd`):

```bash
qemu-system-aarch64 -machine virt -cpu max -m 4G -smp 2 \
    -bios /usr/share/edk2/aarch64/QEMU_EFI.fd \
    -cdrom ~/build/iso-arm/koppie-*.iso -display gtk
```

(`-cpu max` matters: the ISO requires ARMv8.2+, older QEMU CPU models are
too old.)

**Live checklist:** same as the x86_64 profile — boot menu, SDDM autologin,
`Ctrl+Shift+Esc` system monitor, `pacman -S koppie-software-centre` **without**
`-Syy` first (seeded sync DBs), Koppie apps launch, `neofetch`, Calamares
languages, install + first-boot re-check.

**Flash to USB** (replace `/dev/sdX` — check with `lsblk` first):

```bash
sudo dd if=~/build/iso-arm/koppie-*.iso of=/dev/sdX bs=4M status=progress conv=fsync oflag=direct
sync
```

Target device must have **UEFI firmware** (Apple Silicon, modern ARM SBCs
with EDK2, ARM laptops).

---

## 7. Release

```bash
gh release create "koppie-arm-$(date +%Y.%m.%d)" ~/build/iso-arm/koppie-*.iso \
    --repo KoppieLinux/<target-repo> --title "Koppie Linux ARM $(date +%Y.%m.%d)" --generate-notes
```

GitHub rejects anything **≥ 2 GiB**, so always run `./verify-iso.sh` first.

---

## 8. Profile layout

```
koppielinux-arm/
├── airootfs/                       # root overlay, copied into the image
│   ├── root/customize_airootfs.sh  # runs in chroot AFTER pacstrap:
│   │                               #   1-5 locale (5 bahasa, en_US primary)
│   │                               #   6 slimming (icon/cursor/locale/docs)
│   │                               #   7 Ctrl+Shift+Esc shortcut
│   │                               #   8 patch calamares-config:
│   │                               #     8a/8b dead URLs + wallpaper (x86)
│   │                               #     8c ARM paths x86_64→aarch64,
│   │                               #        vmlinuz-linux-lts→vmlinuz-linux
│   ├── root/syncdb/                # core.db + extra.db + koppie.db seed
│   ├── etc/systemd/system/koppie-seed-syncdb.service
│   ├── etc/pacman.conf             # ships drzee + koppie/aarch64 to target
│   └── etc/pacman.d/hooks/
├── grub/                           # loopback.cfg only (kernel: vmlinuz-linux)
├── efiboot/                        # systemd-boot entries (UEFI)
├── packages.aarch64                # plain names, sorted LC_ALL=C, no comments
├── pacman.conf                     # build-time: Architecture=aarch64 + drzee
├── profiledef.sh                   # arch="aarch64", uefi.systemd-boot only
├── build.sh                        # sudo + qemu-user-static + binfmt + mkarchiso
└── verify-iso.sh                   # arch-aware integrity + size checks
```

Not in this repo: `~/build/` (work, ISO, logs).

### Things worth knowing before you edit

* `_make_custom_airootfs` runs **before** `pacstrap` (mkarchiso lines
  1861 vs 1862), so files dropped in `airootfs/` **cannot** override files
  owned by a package. Post-install fixes that must beat a package go into
  `customize_airootfs.sh` — that is why the Calamares ARM path patch lives in
  section **8c** and not in `airootfs/etc/calamares/`.
* Section 8c ends with a **hard guard**: if `x86_64` or `linux-lts` still
  appears anywhere under `/etc/calamares/` after patching, the build aborts.
  Better to fail in chroot than on the user's machine.
* `mkinitcpio`'s `microcode` hook stays in HOOKS — on aarch64 it prints
  `architecture 'aarch64' not supported, skipping hook` and returns (no error).
* mkarchiso's cleanup runs **after** `customize_airootfs.sh` and deletes
  `/var/lib/pacman/sync` and `/boot` — that is why the sync-db seed lives in
  `/root/syncdb/` (untouched by cleanup) and is copied into place at first boot.
* Refresh the seed before a release so the shipped database isn't stale:

  ```bash
  sudo pacman -Syy
  cp /var/lib/pacman/sync/{core,extra,koppie}.db airootfs/root/syncdb/
  ```

  (The sync DBs must come from a machine whose `pacman.conf` points at the
  aarch64 repos — copying x86_64 DBs into an ARM ISO breaks `pacman -S`.)

---

## 9. Differences from the x86_64 profile (`koppielinux`)

| Area | x86_64 | aarch64 (this profile) |
|---|---|---|
| Kernel | `linux-lts` + `linux-lts-headers` | `linux` + `linux-headers` + `linux-dtbs` |
| Boot | BIOS (syslinux) + UEFI (systemd-boot) | **UEFI only** — `syslinux/` removed, memtest entries removed |
| Microcode | `intel-ucode`, `amd-ucode` | dropped (no x86 ucode on ARM) |
| Memory test | `memtest86+`, `memtest86+-efi` | dropped |
| Repos | official Arch (`$mirrorlist`) + koppie/x86_64 | Arch Linux Ports (drzee, `forge`+`core`+`extra`) + koppie/aarch64 |
| `profiledef.sh` | `bootmodes=('bios.syslinux' 'uefi.systemd-boot')` | `arch="aarch64"`, `bootmodes=('uefi.systemd-boot')`, `kernel_params_aarch64` |
| Cross-build | not needed | `qemu-user-static` + binfmt + `systemd-ukify` (stubble/DTB merge) |
| Calamares config | shipped as-is by `calamares-config-koppie` | patched in `customize_airootfs.sh` 8c (paths `x86_64`→`aarch64`, `vmlinuz-linux-lts`→`vmlinuz-linux`) |
| `verify-iso.sh` | `BOOTx64.EFI`, `x86_64/` paths | `BOOTAA64.EFI`, `aarch64/` paths + ARM64/AArch64 binary checks |
| Output | `~/build/iso/koppie-*-x86_64.iso` | `~/build/iso-arm/koppie-*-aarch64.iso` |

`calamares` and `yay` aarch64 binaries are produced by the
`build-aarch64.yml` GitHub Actions workflow in `koppie-repo` (Arch Linux
Ports chroot, `makepkg -A`), not built on this host.
