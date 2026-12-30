# Prebuilt Non-Proprietary Artifacts (Gitignored)

All binary files in this directory are excluded from git by `.gitignore`; only this file and [SHA256SUMS](SHA256SUMS) are tracked.

**No proprietary OEM firmware is placed here.** Specifically, `jmsd-root-b3.img` (which contains a unit's own `rtl8822cs_*` Bluetooth firmware), `video_ucode.bin`, and OP-TEE `.ta` files are intentionally excluded.

| File | Provenance | Purpose |
| --- | --- | --- |
| `boot-ml-usb-b3.img` | Repacked from upstream `jmsc200a-linux-0.1.0-beta3.zip` via `01_build_artifacts.py` | Mainline `7.3.9-jmsc200a-b3` kernel + initramfs with 5 zero-dep USB modules (**incl. `uas.ko`** for UASP SATA-to-USB3 HDDs) |
| `jmsd200a-b3-hs200.dtb` | Compiled from `dts/meson-sc2-s905x4-jio-jmsd200a.dts` (`-p 16384`) | `JMSD200A` board DTB (**HS200 only — no `mmc-hs400-1_8v;`**) |
| `modules-7.3.9-jmsc200a-b3.tar.gz` | Dumped from `beta3` `rescue.img` payload | Kernel modules (`rtw88_8822cs.ko`, `aml-vdec-drv.ko`, `meson-ir.ko`, `snd-soc-meson-g12a-tohdmitx.ko`, `ge2d.ko`, `dm-mod.ko`, `uas.ko`, ...) |
| `main-rootfs.tar.gz` | Dumped from `beta3` `rescue.img` payload | Base Debian 13 (trixie) arm64 rootfs |
| `tee-supplicant` + `optee-client-LICENSE` | Extracted from `beta3` `main-rootfs.tar.gz` | `optee_client 4.5.0` built with **`RPMB_EMU=OFF`** (BSD-2-Clause) |
| `jmsc200a-env` | Extracted from `beta3` zip | CRC32-verified U-Boot `env` reader/writer |
| `jmsc200a-libva-v4l2-request_1.2-5jmsc1_arm64.deb` | Built via `build/build-libva-v4l2-request.sh` (commit `0a5aa2b3...` + patches `0001`–`0005`) | VA-API stateless decoder driver (`v4l2_request_drv_video.so`, GPL-3.0-or-later) |

Verify local copies:
```bash
(cd prebuilt && sha256sum -c SHA256SUMS)
```
Regenerate from upstream sources anytime with `scripts/01_build_artifacts.py` and `scripts/06_build_vaapi_deb.sh` (or build kernel from source next time per [docs/MAINLINE_KERNEL_ROADMAP.md](../docs/MAINLINE_KERNEL_ROADMAP.md)).
