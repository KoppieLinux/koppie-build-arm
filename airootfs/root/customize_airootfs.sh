#!/usr/bin/env bash
# Jalankan di chroot target SETELAH pacstrap (oleh mkarchiso).
# Fungsi: batasi daftar bahasa yang ditawarkan Calamares + generate locale.
set -euo pipefail

# ------------------------------------------------------------------
# 1) Daftar locale yang KITA izinkan (sesuai permintaan):
#    - English US & UK  (URUTAN PERTAMA = bahasa utama)
#    - Indonesia
#    - Sirilik  -> Rusia
#    - Hijaiyah -> Arab
# ------------------------------------------------------------------
KEEP_LOCALES=(
    en_US.UTF-8
    en_GB.UTF-8
    id_ID.UTF-8
    ru_RU.UTF-8
    ar_SA.UTF-8
)
# Bahasa utama sistem
DEFAULT_LOCALE="en_US.UTF-8"

# ------------------------------------------------------------------
# 2) Calamares baca locale dari (urutan prioritas):
#      /usr/share/i18n/SUPPORTED  -> /etc/locale.gen -> locale -a
#    Karena SUPPORTED punya glibc (501 entry, semua bahasa muncul),
#    kita TIMPA isinya cuma dengan locale pilihan kita.
# ------------------------------------------------------------------
SUPPORTED=/usr/share/i18n/SUPPORTED
if [[ -f ${SUPPORTED} ]]; then
    tmp="$(mktemp)"
    for loc in "${KEEP_LOCALES[@]}"; do
        # cari baris aslinya (bisa "xx_YY.UTF-8 UTF-8" atau "xx_YY ISO-8859-1")
        line="$(grep -m1 -E "^${loc}( |$)" "${SUPPORTED}" || true)"
        if [[ -z ${line} ]]; then
            # fallback: charset UTF-8
            line="${loc} UTF-8"
        fi
        printf '%s\n' "${line}" >>"${tmp}"
    done
    cat "${tmp}" >"${SUPPORTED}"
    rm -f "${tmp}"
fi

# ------------------------------------------------------------------
# 3) /etc/locale.gen -> cuma locale pilihan, semua uncommented
# ------------------------------------------------------------------
{
    for loc in "${KEEP_LOCALES[@]}"; do
        printf '%s UTF-8\n' "${loc}"
    done
} >/etc/locale.gen

# ------------------------------------------------------------------
# 4) Generate archive locale-nya (biar live system & hasil install
#    langsung punya locale tersebut, gak perlu locale-gen manual)
# ------------------------------------------------------------------
locale-gen || true

# ------------------------------------------------------------------
# 5) Default locale live system (bahasa utama = English US)
# ------------------------------------------------------------------
printf 'LANG=%s\n' "${DEFAULT_LOCALE}" >/etc/locale.conf

# ==================================================================
# 6) HEMAT UKURAN ISO
#    Semua di bawah ini file bawaan package (bukan konfigurasi),
#    jadi aman dihapus. Kalau user `pacman -Syu`, file balik lagi
#    (cuma makan disk user, gak ngaruh ke ISO).
# ==================================================================

# 6a) Ikon: kdeglobals cuma pakai "Tela-black" -> buang 42 variant lain
#     (~1.16 GB). Cursor cuma "Bibata-Modern-Classic" -> buang 11 lain (~297 MB).
KEEP_TELA=(Tela-black Tela-black-dark Tela-black-light)
for d in /usr/share/icons/Tela*; do
    [[ -e ${d} ]] || continue
    base="$(basename "${d}")"
    keep=0
    for k in "${KEEP_TELA[@]}"; do
        [[ ${base} == "${k}" ]] && keep=1
    done
    [[ ${keep} -eq 0 ]] && rm -rf "${d}"
done

for d in /usr/share/icons/Bibata*; do
    [[ -e ${d} ]] || continue
    [[ "$(basename "${d}")" == "Bibata-Modern-Classic" ]] || rm -rf "${d}"
done

# 6b) Terjemahan aplikasi: cuma bahasa yang kita izinkan.
#     locale.alias (file, bukan direktori) ikut kelewat -> otomatis aman.
KEEP_LOCALE_DIRS=(en en_GB id ru ar)
for d in /usr/share/locale/*/; do
    [[ -d ${d} ]] || continue
    base="$(basename "${d}")"
    keep=0
    for k in "${KEEP_LOCALE_DIRS[@]}"; do
        [[ ${base} == "${k}" ]] && keep=1
    done
    [[ ${keep} -eq 0 ]] && rm -rf "${d}"
done

# 6c) Dokumentasi. /usr/share/licenses TIDAK disentuh (wajib buat rilis).
#     Tapi 46 file lisensi yang nyasar di /usr/share/doc diselamatin dulu.
if [[ -d /usr/share/doc ]]; then
    _lictmp="$(mktemp -d)"
    while IFS= read -r -d '' f; do
        mkdir -p "${_lictmp}/$(dirname "${f}")"
        cp -a "${f}" "${_lictmp}/${f}"
    done < <(find /usr/share/doc -maxdepth 2 \
        \( -iname 'COPYING*' -o -iname 'LICENSE*' -o -iname 'copyright*' \) \
        -type f -print0 2>/dev/null)
    rm -rf /usr/share/doc
    if [[ -d ${_lictmp}/usr/share/doc ]]; then
        mkdir -p /usr/share/doc
        cp -a "${_lictmp}/usr/share/doc/." /usr/share/doc/
    fi
    rm -rf "${_lictmp}"
fi

# 6d) Info manuals + GIR (cuma dibutuhin waktu build, runtime gak baca)
rm -rf /usr/share/info /usr/share/gir-1.0

# 6e) Kernel build tree (linux-headers): buang artefak yang GAK
#     dipakai DKMS / modul external:
#       - vmlinux  (ELF debug, 78 MB raw / ~15 MB terkompres)
#       - rust/    (.rmeta hasil build, 124 MB raw / ~25 MB terkompres)
#     TES TERBUKTI (2026-12-17): build modul external (hello.ko) jalan
#     normal TANPA keduanya, selama .config, Module.symvers, scripts/,
#     include/ tetap utuh -> koppie-driver-manager aman.
#     Kalau suatu saat butuh lagi: pacman -S linux-headers
for _kd in /usr/lib/modules/*/build; do
    [[ -d ${_kd} ]] || continue
    rm -rf "${_kd}/vmlinux" "${_kd}/rust"
done
unset _kd

# 6f) Halaman man (~119 MB raw / ~44 MB terkompres).
#     man-db tetap kepasang, cuma isinya yang dikosongin -> `man ls`
#     bilang "No manual entry". Kalau butuh: pacman -S man-pages
rm -rf /usr/share/man

# 6g) Bantuan offline LibreOffice (~63 MB raw / ~5 MB terkompres).
#     Menu Help di LO tetap ada (arahin ke help online).
rm -rf /usr/lib/libreoffice/help

# ==================================================================
# 7) SHORTCUT SYSTEM MONITOR = Ctrl+Shift+Esc (kayak Task Manager)
#    Dua lapis biar awet:
#      a) default di .desktop file (X-KDE-Shortcuts)
#      b) nilai tersimpan di kglobalshortcutsrc (dibaca kglobalacceld)
#    Kalau user nanti `pacman -Syu` dan (a) balik ke Meta+Esc,
#    (b) tetap ngunci Ctrl+Shift+Esc.
# ==================================================================
_sysmon_desktop=/usr/share/applications/org.kde.plasma-systemmonitor.desktop
if [[ -f ${_sysmon_desktop} ]]; then
    sed -i 's|^X-KDE-Shortcuts=.*|X-KDE-Shortcuts=Ctrl+Shift+Esc|' "${_sysmon_desktop}"
fi

# ==================================================================
# 8) PATCH paket calamares-config-koppie (1.0.0-3) PASCA-pacstrap.
#    PKGBUILD paket ini gak ada di repo manapun (koppie-aur ilang,
#    GitHub cuma simpen binari) -> gak bisa dibetulin di sumbernya,
#    jadi kita timpa isinya di sini. Kenapa DI SINI dan bukan di
#    airootfs/?  `_make_custom_airootfs` jalan SEBELUM `_make_packages`
#    (mkarchiso baris 1861 vs 1862), jadi file airootfs ketimpa lagi
#    sama pacman. Script ini jalan SETELAH pacstrap -> aman.
#
#    Isi patch (URL repo LAMA maularaihan-git udah 404 / repo dihapus):
#    a) shellprocess.conf : buang command sed yang gak pernah match
#                           pacman.conf sekarang DAN kalau match bakal
#                           nulis URL mati -> landmine, buang aja.
#    b) branding.desc     : 4 URL tombol (product/support/knownIssues/
#                           releaseNotes) + path wallpaper yang gak ada.
# ==================================================================

# 8a) shellprocess.conf -> hapus BLOK "- command: ..." + "timeout:"-nya
_sc=/etc/calamares/modules/shellprocess.conf
if [[ -f ${_sc} ]] && grep -q 'maularaihan-git' "${_sc}"; then
    awk 'BEGIN { skip = 0 }
         /^    - command:.*maularaihan-git/ { skip = 1; next }
         skip == 1 && /^      timeout:/    { skip = 0; next }
         { print }' "${_sc}" >"${_sc}.tmp"
    mv "${_sc}.tmp" "${_sc}"
fi

# 8b) branding.desc -> URL repo baru + wallpaper yang beneran ada
_bd=/etc/calamares/branding/koppie/branding.desc
if [[ -f ${_bd} ]]; then
    sed -i \
        -e 's|https://github.com/maularaihan-git/koppie-repo|https://github.com/KoppieLinux/koppie-repo|g' \
        -e 's|^    productWallpaper:.*|    productWallpaper:  /usr/share/wallpapers/koppie/wallpaper.png|' \
        "${_bd}"
fi

# 8c) ARM (aarch64): patch path arch di config calamares-config-koppie.
#     Paketnya arch='any' -> isi file IDENTIK dengan versi x86_64, jadi
#     path-nya masih nunjuk:
#       /run/archiso/bootmnt/koppie/x86_64/airootfs.sfs
#       /run/archiso/bootmnt/koppie/boot/x86_64/vmlinuz-linux-lts
#     Padahal di ISO ARM path-nya aarch64 + vmlinuz-linux. Tanpa patch ini
#     Calamares mati di halaman pertama ("File installer Koppie tidak
#     ditemukan") atau unpackfs gagal cari sfs.
#     Kenapa DI SINI: sama kayak 8a/8b — file airootfs/ ketimpa pacman
#     (_make_custom_airootfs jalan sebelum _make_packages).
#     Idempoten: kalau paketnya suatu saat udah bener (path aarch64),
#     pola gak akan match dan tidak terjadi apa-apa.
# ==================================================================
for _cf in unpackfs.conf shellprocess.conf contextualprocess.conf; do
    _cfp="/etc/calamares/modules/${_cf}"
    [[ -f ${_cfp} ]] || continue
    sed -i \
        -e 's|koppie/x86_64/|koppie/aarch64/|g' \
        -e 's|koppie/boot/x86_64/|koppie/boot/aarch64/|g' \
        -e 's|koppie/x86_64|koppie/aarch64|g' \
        -e 's|koppie/boot/x86_64|koppie/boot/aarch64|g' \
        -e 's|vmlinuz-linux-lts|vmlinuz-linux|g' \
        -e 's|packages\.x86_64|packages.aarch64|g' \
        "${_cfp}"
done
unset _cf _cfp
# Verifikasi keras: setelah patch, NOL kemunculan x86_64 / linux-lts
# di config calamares. Kalau masih ada -> build harus gagal keras di sini
# (lebih baik mati sekarang daripada Calamares error di mesin user).
if grep -rn 'x86_64\|linux-lts' /etc/calamares/ 2>/dev/null | grep -v '^Binary'; then
    echo "FATAL: config calamares masih menyimpan path x86_64 / linux-lts!" >&2
    exit 1
fi

# ==================================================================
# 9) SDDM (layar login) -> background wallpaper Koppie.
#    Tema breeze bawaan paket plasma-desktop default-nya nunjuk:
#      background=/usr/share/wallpapers/Next/contents/images/5120x2880.png
#    yang GAK ADA di ISO -> Main.qml tetap `type=image` tapi source-nya
#    gagal load -> layar login jatuh ke color=#1d99f3 (biru polos).
#    theme.conf milik plasma-desktop -> patch PASCA-pacstrap (sama
#    kayak section 8, biar gak ketimpa pacman). Idempoten: seluruh
#    baris `background=` ditimpa, jalan berulang aman.
#    QML-nya: sceneBackgroundImage: config.background, fillMode
#    PreserveAspectCrop -> wallpaper 1920x1080 nge-fill layar login.
# ==================================================================
_breeze=/usr/share/sddm/themes/breeze/theme.conf
if [[ -f ${_breeze} ]]; then
    sed -i 's|^background=.*|background=/usr/share/wallpapers/koppie/wallpaper.png|' "${_breeze}"
fi
unset _breeze

exit 0
