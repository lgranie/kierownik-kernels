# Custom kernels

Each machine gets its own lean, hand-trimmed kernel fragment on top of shared
layers — `kernels/common.config` (hardware platform, drivers, disk formats),
`kernels/common/bootc.config` (bootc image model + container stack), for Intel
images `kernels/common/intel/common.config` + a per-generation fragment
`kernels/common/intel/{kaby_lake,alder_lake}.config` (pstate, idle, i915,
`NR_CPUS`, ...), and, for
human-facing images only, `kernels/common/workstation.config` (wireless,
audio, bluetooth):

| Image      | Machine                 | CPU / iGPU                        | Config                                                                                          |
| ---------- | ----------------------- | --------------------------------- | ----------------------------------------------------------------------------------------------- |
| `krw-5290` | Dell Latitude 5290 2-in-1 | Intel Kaby Lake, UHD 620        | `common.config` + `common/bootc.config` + `common/intel/common.config` + `common/intel/kaby_lake.config` + `common/workstation.config` + `5290.config` |
| `krw-8745` | Chuwi AuBox 8745        | AMD Ryzen 7 8745HS, Radeon 780M  | `common.config` + `common/bootc.config` + `common/workstation.config` + `8745.config` |
| `krw-x4cxl`| Topton X4C-XL           | Intel N100 (Alder Lake-N) | `common.config` + `common/bootc.config` + `common/intel/common.config` + `common/intel/alder_lake.config` + `x4cxl.config` |

## How it works

GitHub Actions (`.github/workflows/build.yml`, matrix over the three machines,
in a `fedora:45` podman container) runs `scripts/build-kernel-rpm.sh`, which:

1. Configures the Fedora source repo and fetches the current `kernel-core`
   SRPM (no manual version bumps).
2. Extracts it with `rpmbuild -bp`, applying the Fedora patches.
3. Merges `kernels/common.config` + `kernels/common/bootc.config`
   [+ `common/intel/common.config` + `common/intel/<gen>.config` for Intel machines]
   [+ the workstation fragment for human-facing machines]
   + the machine fragment via `scripts/kconfig/merge_config.sh -m`
   (later files win on conflict), then runs `make olddefconfig`
   (every option listed in no file gets its Kconfig default), and asserts a
   few load-bearing options survived (fail-loud on SRPM/config drift).
4. Builds with `make bzImage modules`.
5. Stages `vmlinuz`, `System.map`, `config` and modules into
   `/usr/lib/modules/<version>-kierownik/` - the location ostree/bootc uses to
   deploy a kernel.
6. Packages everything into `kernel-kierownik-<machine>-<version>-0.<date>.fcXX.rpm`
   via `rpmbuild -bb` (`scripts/kernel-kierownik.spec.in`).

The workflow publishes one GitHub Release per run, tagged
`kernels-<kver>-<YYYYMMDD>`, holding all 3 machine RPMs plus one combined
`SHA256SUMS`. The
[kierownik](https://github.com/lgranie/kierownik) image build downloads the
pinned release, verifies the checksum, installs it, and removes the stock
Fedora kernels so the image ships a single kernel. Bumping the kernel = bump
the release tag pinned in kierownik's `recipes/kernel/install-<machine>.yml`.

## Editing the configs

Only the options that matter are listed; `make olddefconfig` fills in the rest
with upstream defaults. Options identical on every machine live in
`kernels/common.config` (platform/drivers) or `kernels/common/bootc.config`
(bootc + containers), Intel-shared bits in `kernels/common/intel/common.config`, generation
bits in `kernels/common/intel/{kaby_lake,alder_lake}.config`,
or, for human-facing images, `kernels/common/workstation.config`
(wireless/audio/bluetooth); only hardware deltas (GPU,
NIC, board sensors) live in `kernels/<machine>.config`. To regenerate a full
`.config` for tweaking:

```bash
# inside the extracted kernel source
cp /path/to/kernels/common.config .config
./scripts/kconfig/merge_config.sh -m -O . .config \
  /path/to/kernels/common/bootc.config \
  /path/to/kernels/common/intel/common.config \
  /path/to/kernels/common/intel/kaby_lake.config `# Intel images only (gen fragment per machine)` \
  /path/to/kernels/common/workstation.config `# human-facing images only` \
  /path/to/kernels/5290.config
make olddefconfig
make menuconfig   # make your changes
# split the result back: platform bits to common.config, bootc bits to
# common/bootc.config, deltas to <machine>.config
```

## Version tracking

The configs are written for the stable line that Fedora 45 ships (kernel
7.x). The build always fetches the current Fedora `kernel-core` SRPM, so no
manual bump is needed. Rebuilds run on push to the configs/script and on a
weekly schedule (Saturdays 05:00 UTC, ahead of kierownik's image build).

## Caveats

- **Secure Boot**: the built kernel is unsigned. Disable Secure Boot or enroll
  MOK keys before rebasing.
- **kargs**: existing `kargs` (e.g. `preempt=full`, `i915.*`, `amd_pstate`)
  are honored - the configs enable `CONFIG_PREEMPT_DYNAMIC`, the matching GPU
  driver and pstate driver.
- **Modules**: this repo has no akmods/dkms packages, so the removed stock
  kernels break nothing.
