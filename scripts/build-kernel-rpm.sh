#!/usr/bin/env bash
# Build a lean, machine-tuned kernel from the Fedora kernel SRPM and package
# it into a kernel-kierownik RPM.
#
# Runs in the fedora container of .github/workflows/build.yml. The workflow
# copies the fragments in as /tmp/kernelsrc/{common,bootc}.config, the optional
# intel-common.config + intel-gen.config (Intel machines only), the optional
# workstation fragment as extra.config (human-facing machines only), the
# machine fragment as machine.config, and the spec template as
# kernel-kierownik.spec.in. Requires
# MACHINE (5290|8745|x4cxl). The RPM is written to /tmp/kernels/x86_64, from
# where the workflow publishes it as a GitHub Release asset.
set -oue pipefail

: "${MACHINE:?set MACHINE to 5290, 8745 or x4cxl}"
SRC_DIR=/tmp/kernelsrc
RPM_DIR=/tmp/kernels
STAGE=${RPM_DIR}/stage
SPEC_IN=${SRC_DIR}/kernel-kierownik.spec.in
# Override the release date when rebuilding against an unchanged SRPM version.
BUILD_DATE=${BUILD_DATE:-$(date +%Y%m%d)}

mkdir -p "${SRC_DIR}" "${RPM_DIR}"
cd "${SRC_DIR}"

# Source repo for fetching the kernel SRPM. It tracks the same release as the
# base image (fedora-bootc), so the SRPM version always matches.
printf '[fedora-source]\nname=Fedora $releasever - Source\nbaseurl=https://dl.fedoraproject.org/pub/fedora/linux/releases/$releasever/Everything/source/tree/\nenabled=1\ngpgcheck=1\nmetadata_expire=6h\n' >/etc/yum.repos.d/fedora-source.repo

# Fetch the exact SRPM the base image ships and let dnf resolve the spec's
# full BuildRequires (rpm refuses to install the SRPM otherwise). Then unpack
# it with the Fedora patches applied (rpmbuild -bp runs the spec's %prep).
dnf download --source kernel-core
dnf -y builddep ./kernel-*.src.rpm >/dev/null
rpm -ivh kernel-*.src.rpm
rpmbuild -bp /root/rpmbuild/SPECS/kernel.spec

# Locate the patched source tree. Fedora's spec nests it several levels deep
# under BUILD/ (kernel-<ver>-build/kernel-<ver>/linux-<ver>-<rel>/), so anchor
# on the kconfig merge script instead of globbing BUILD/kernel-*.
SRCTREE="$(dirname "$(dirname "$(dirname "$(find /root/rpmbuild/BUILD -type f \
  -path '*/scripts/kconfig/merge_config.sh' -print -quit 2>/dev/null)")")")"
[[ -d "${SRCTREE}" ]] || {
  echo "kernel source tree not found under /root/rpmbuild/BUILD" >&2
  exit 1
}

# Merge the shared base (common.config) with the bootc/container base
# (bootc.config), the optional Intel base + generation fragments
# (intel-common.config, intel-gen.config, only copied in by Intel images),
# the optional workstation fragment (extra.config, only copied in by
# human-facing images) and the machine fragment (machine.config); later
# files win on conflict. Every option missing from all files gets its
# Kconfig default via olddefconfig.
[[ -f "${SRC_DIR}/common.config" && -f "${SRC_DIR}/bootc.config" && -f "${SRC_DIR}/machine.config" ]] ||
  {
    echo "missing ${SRC_DIR}/common.config, bootc.config or machine.config" >&2
    exit 1
  }
cp "${SRC_DIR}/common.config" "${SRCTREE}/.config"
fragments=("${SRC_DIR}/bootc.config")
[[ -f "${SRC_DIR}/intel-common.config" ]] && fragments+=("${SRC_DIR}/intel-common.config")
[[ -f "${SRC_DIR}/intel-gen.config" ]] && fragments+=("${SRC_DIR}/intel-gen.config")
[[ -f "${SRC_DIR}/extra.config" ]] && fragments+=("${SRC_DIR}/extra.config")
fragments+=("${SRC_DIR}/machine.config")
"${SRCTREE}/scripts/kconfig/merge_config.sh" -m -O "${SRCTREE}" \
  "${SRCTREE}/.config" "${fragments[@]}"
make -C "${SRCTREE}" olddefconfig

# olddefconfig silently drops options unknown to this SRPM; fail loud if a
# load-bearing one vanished (e.g. configs written against a newer Fedora).
for opt in 'CONFIG_LOCALVERSION="-kierownik"' 'CONFIG_PREEMPT_DYNAMIC=y' \
  'CONFIG_PREEMPT_LAZY=y' 'CONFIG_LRU_GEN=y' 'CONFIG_LRU_GEN_ENABLED=y' \
  'CONFIG_TRANSPARENT_HUGEPAGE=y' 'CONFIG_TRANSPARENT_HUGEPAGE_MADVISE=y' \
  'CONFIG_TCP_CONG_BBR=m' 'CONFIG_NET_SCH_FQ=m' \
  'CONFIG_NLS_CODEPAGE_437=y' 'CONFIG_NLS_ISO8859_1=y' 'CONFIG_NLS_ASCII=y' \
  'CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y' 'CONFIG_EXT4_FS_SECURITY=y'; do
  grep -qx "${opt}" "${SRCTREE}/.config" || {
    echo "missing ${opt} after olddefconfig (SRPM too old/new for these configs)" >&2
    exit 1
  }
done
# Machine-specific pins (BFQ ships only on workstation images, AMD mode only
# on 8745) — x4cxl/Intel builds must not be failed for their absence.
case "${MACHINE}" in
  5290 | 8745)
    grep -qx 'CONFIG_IOSCHED_BFQ=m' "${SRCTREE}/.config" || {
      echo "missing CONFIG_IOSCHED_BFQ=m after olddefconfig" >&2
      exit 1
    }
    grep -qx 'CONFIG_SND_HDA_POWER_SAVE_DEFAULT=10' "${SRCTREE}/.config" || {
      echo "missing CONFIG_SND_HDA_POWER_SAVE_DEFAULT=10 after olddefconfig" >&2
      exit 1
    }
    ;;
esac
[[ "${MACHINE}" != "8745" ]] || grep -qx 'CONFIG_X86_AMD_PSTATE_DEFAULT_MODE=3' "${SRCTREE}/.config" || {
  echo "missing CONFIG_X86_AMD_PSTATE_DEFAULT_MODE=3 after olddefconfig" >&2
  exit 1
}
# 8745 is the only VM host: passthrough must survive olddefconfig too.
if [[ "${MACHINE}" == "8745" ]]; then
  for opt in 'CONFIG_AMD_IOMMU=y' 'CONFIG_VFIO=m' 'CONFIG_VFIO_PCI=m' 'CONFIG_IOMMUFD=m' 'CONFIG_KVM_AMD=m'; do
    grep -qx "${opt}" "${SRCTREE}/.config" || {
      echo "missing ${opt} after olddefconfig" >&2
      exit 1
    }
  done
fi
# 5290 idle/power pins (choice options are the likeliest to silently drift).
if [[ "${MACHINE}" == "5290" ]]; then
  for opt in 'CONFIG_NO_HZ_IDLE=y' 'CONFIG_CPU_IDLE_GOV_MENU=y' \
    'CONFIG_PSI=y'; do
    grep -qx "${opt}" "${SRCTREE}/.config" || {
      echo "missing ${opt} after olddefconfig" >&2
      exit 1
    }
  done
fi

# Compile the kernel and modules. Per-machine -march via KCFLAGS: upstream
# has no Kconfig symbol for ISA levels (only X86_NATIVE_CPU, which would tune
# for the CI runner). KCFLAGS is appended last in the top Makefile, so it
# wins over the arch flags. All targets are x86-64-v3-capable (AVX2/BMI2).
case "${MACHINE}" in
  8745) march=znver4 ;;
  *) march=x86-64-v3 ;;
esac
echo "KCFLAGS=-march=${march}"
KCFLAGS="-march=${march}" KCPPFLAGS="-march=${march}" \
  make -C "${SRCTREE}" -j"$(nproc)" bzImage modules

# Stage the install tree exactly as it should appear under /usr.
KREL="$(make -C "${SRCTREE}" --no-print-directory kernelrelease | tail -n1)"
KVER="${KREL%-*}"
make -C "${SRCTREE}" INSTALL_MOD_PATH="${STAGE}/usr" INSTALL_MOD_STRIP=1 modules_install
depmod -b "${STAGE}/usr" "${KREL}"

# modules_install drops build/source symlinks pointing back into this builder
# tree; they would be absolute and dangling in the image (and we ship no
# akmods/dkms or /usr/src), so drop them.
rm -f "${STAGE}/usr/lib/modules/${KREL}/build" "${STAGE}/usr/lib/modules/${KREL}/source"

install -Dm644 "${SRCTREE}/arch/x86/boot/bzImage" "${STAGE}/usr/lib/modules/${KREL}/vmlinuz"
install -Dm644 "${SRCTREE}/System.map" "${STAGE}/usr/lib/modules/${KREL}/System.map"
install -Dm644 "${SRCTREE}/.config" "${STAGE}/usr/lib/modules/${KREL}/config"

# Package the staged tree into a versioned RPM.
sed -e "s|@KVER@|${KVER}|g" -e "s|@KREL@|${KREL}|g" \
  -e "s|@MACHINE@|${MACHINE}|g" -e "s|@BUILD_DATE@|${BUILD_DATE}|g" \
  "${SPEC_IN}" >"${SRC_DIR}/kernel-kierownik.spec"
rpmbuild -bb "${SRC_DIR}/kernel-kierownik.spec" \
  --define "_sourcedir ${RPM_DIR}" --define "_rpmdir ${RPM_DIR}"

ls -la "${RPM_DIR}"/x86_64/*.rpm
