# kierownik-kernels

Lean, machine-tuned kernels for [kierownik](https://github.com/lgranie/kierownik),
built on GitHub Actions and published as RPMs on GitHub Releases.

Kierownik image builds download a **pinned** release
(`kernels-<kver>-<YYYYMMDD>`, one release holding all 3 machine RPMs), verify
the machine's entry in its combined `SHA256SUMS`, and install it as the
only kernel in the image. To ship a new kernel: push a config/script change
here (or wait for the weekly Saturday rebuild), then bump the tag pinned in
kierownik's `recipes/kernel/install-<machine>.yml`.

## Machines

| Machine | Hardware              | Config                                                                                          |
| ------- | --------------------- | ----------------------------------------------------------------------------------------------- |
| `5290`  | Dell Latitude 5290    | `common.config` + `common/bootc.config` + `common/intel/common.config` + `common/intel/kaby_lake.config` + `common/workstation.config` + `5290.config` |
| `8745`  | Chuwi AuBox 8745      | `common.config` + `common/bootc.config` + `common/workstation.config` + `8745.config`           |
| `x4cxl` | Topton X4C-XL (N100)  | `common.config` + `common/bootc.config` + `common/intel/common.config` + `common/intel/alder_lake.config` + `x4cxl.config`                |

Details, config editing, and caveats (unsigned kernel / Secure Boot): see
[`kernels/README.md`](kernels/README.md).

## Local build

```bash
podman run --rm -it \
  -e MACHINE=5290 \
  -v "$PWD/kernels/common.config:/tmp/kernelsrc/common.config:ro" \
  -v "$PWD/kernels/common/bootc.config:/tmp/kernelsrc/bootc.config:ro" \
  -v "$PWD/kernels/common/intel/common.config:/tmp/kernelsrc/intel-common.config:ro" \
  -v "$PWD/kernels/common/intel/kaby_lake.config:/tmp/kernelsrc/intel-gen.config:ro" \
  -v "$PWD/kernels/common/workstation.config:/tmp/kernelsrc/extra.config:ro" \
  -v "$PWD/kernels/5290.config:/tmp/kernelsrc/machine.config:ro" \
  -v "$PWD/scripts:/tmp/kernelsrc/scripts:ro" \
  -v /tmp/kernels:/tmp/kernels \
  quay.io/fedora/fedora:45 bash -c 'cp /tmp/kernelsrc/scripts/* /tmp/kernelsrc/ && chmod +x /tmp/kernelsrc/build-kernel-rpm.sh && /tmp/kernelsrc/build-kernel-rpm.sh'
# RPM lands in /tmp/kernels/x86_64/
```

Drop the `intel-common.config` / `intel-gen.config` / `extra.config` mounts for machines that skip them
(see matrix in `.github/workflows/build.yml`).
