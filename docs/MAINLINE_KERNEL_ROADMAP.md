# Mainline Kernel Roadmap (Rebasing onto Linus' `torvalds/linux`)

Today this repo imports prebuilt `7.3.9-jmsc200a-b3` binaries (from upstream `linux-amlogic-sc2` tag `sc2-v7.3.9-v6.0`, commit `f071cbe4f`) plus our `JMSD200A` DTS, CEC, and MMC timeout patches in [patches/kernel/](../patches/kernel/).

When rebasing cleanly onto **Linus' mainline `torvalds/linux`** (as individual subsystems merge upstream), track these required SC2 patch groups:

## 1. Our `JMSD200A` Board Delta (`patches/kernel/`)
- `0001-arm64-dts-amlogic-add-Jio-JMSD200A-board-DTS-on-sc2-.patch`
- `0002-arm64-dts-amlogic-jmsd200a-drop-mmc-hs400-1_8v-use-H.patch`
- `0003-media-cec-meson-ao-cec-g12a-add-SC2-S905X4-CEC-B.patch`
- `0004-arm64-dts-amlogic-jmsd200a-enable-HDMI-CEC.patch`
- `0005-mmc-meson-gx-Time-out-requests-the-controller-never-.patch` *(backported from `sc2-v7.3.9-v6.1` commit `ea84c2e1c`; prevents infinite D-state hangs if `meson-gx-mmc` misses an IRQ for eMMC or SDIO Wi-Fi)*
- **Intentionally skipped from `sc2-v7.3.9-v6.1`:** `bf789bfdb`, `218d2a2c8`, and `c66b5d0ec` only concern eMMC `HS400` tuning/fallback. They do not affect USB flash drive/SSD/HDD rootfs devices, and are unnecessary while `JMSD200A` stays on `HS200` via patch `0002`.
- Board-specific highlights vs `jmsc200a`: active-low `gpio-leds` (`jmsd:green:power` `gpiod 11`, `jmsd:red:power` `gpioz 9`), `RTL8822CS` (`realtek,rtl8822cs-bt`), `HS200`-only eMMC (`BJTD4R`), `dr_mode="host"` on both USB controllers.

## 2. Upstream SC2 Patch Groups Required Until Merged in `torvalds/linux`
From `linux-amlogic-sc2` `sc2-v7.3.9-v6.0` (`f071cbe4f`):
1. **HDMI Audio (`tohdmitx`):** `163f9cc10` (`amlogic,sc2-tohdmitx` — bits 28 & 29 instead of bit 31) + SC2 `audio` bus / `tdmif_b` routing.
2. **CPU Frequency & Clocks:**
   - `53af42669` (`cpufreq: Add a driver for the Amlogic SC2 speed bins`)
   - `5e0c37761` (CPU voltages for speed bins 2 and 3)
   - `8d8ad8970` (`clk: meson: sc2-cpu`: DSU scaling)
   - `6f406aaf7` (`clk: meson: s4-pll`: SC2 system PLL rate)
   - `6fbdfc9f1` (`clk: meson: s4-pll`: keep SC2 GP0 PLL running for Mali-G31 846 MHz)
   - `f071cbe4f` (`sc2`: fix 800 MHz GPU OPP rounding by 1 Hz)
3. **A4 Pin Controller:** `7fcff5aaa`, `2c93f93b2`, `fa0b15ed4` (`pinctrl: amlogic-a4`).
4. **Hardware Video Decoder (`aml-vdec-drv`) & OP-TEE:**
   - `ad164d41a` (`tee: optee`: accept unimplemented supplicant device enumeration)
   - `685a92e0d`, `aed0d8a20`, `22868e252`, `5e84d9a31`, `86b8f2393`, `ee6019002`, `c8eb05384`, `52ecc4512` (SC2 stateless V4L2 decoder workqueue, H.264/HEVC/VP9/AV1, 800 MHz clock).
5. **Display (`meson-drm` / `meson-dw-hdmi`):** seamless bootloader HDMI link adoption, 4K60/HDR10/VRR fixes, HPD EDID retry.
6. **USB 3.0 PHY & `uas.ko`:** `phy-meson-g12a-usb3-pcie` SC2 PCIe PLL/reset support; keep `CONFIG_USB_UAS=y` or include `uas.ko` in initramfs, plus `CONFIG_BLK_DEV_DM=m`, `CONFIG_LIRC=y` (optional if raw `/dev/lirc0` is desired).
7. **Wireless:** `rtw88_8822cs` SDIO support (`RTL8822CS` runtime-only FW fallback).
8. **HDMI CEC (`aocec@fe044000`) — SOLVED & LIVE-VERIFIED:**
   - Patches exported in [patches/kernel/0003-media-cec-meson-ao-cec-g12a-add-SC2-S905X4-CEC-B.patch](../patches/kernel/0003-media-cec-meson-ao-cec-g12a-add-SC2-S905X4-CEC-B.patch) and [patches/kernel/0004-arm64-dts-amlogic-jmsd200a-enable-HDMI-CEC.patch](../patches/kernel/0004-arm64-dts-amlogic-jmsd200a-enable-HDMI-CEC.patch).
   - Enable `CONFIG_MEDIA_CEC_RC=y` on the next full kernel rebuild for kernel-side TV remote `/dev/input` keys.
9. **Future (`beta4`+):** IR keymaps, `cpuidle`/suspend-resume, Mesa `26.3` close-window fix.

### Ground-Truth SC2 HDMI-CEC Hardware Notes (Verified Live on Android `dump_reg` + Linux `/dev/cec0`)
- **Base / Size:** `0xfe044000` / `0x100` (`apb4` offset `0x44000`); SC2 CEC-B register offset is **`+0x38`** (`GEN_CNTL=0x40`, `RW=0x44`, `INTR_MASKN=0x48`, `INTR_CLR=0x4c`, `INTR_STAT=0x50`)
- **IRQ:** `hdmi_aocecb` = `<GIC_SPI 180 IRQ_TYPE_EDGE_RISING>` (`0xb4`, GICv2 `212`); `hdmi_aocec` = SPI `179` (`0xb3`)
- **Pinmux (`ee_cecb`):** `GPIOH_3`, function `cec_b` (`AML_PINMUX(AMLOGIC_GPIO_H, 3, 5)`)
- **Clocks:** `cecb_32k_clkout` (`CLKID_CECB_32K_CLKOUT = 21`, `32768 Hz` via `assigned-clocks` because `s4_cecb_32k_sel` lacks `CLK_SET_RATE_PARENT`) + bus gate `s4_cec` (`CLKID_CEC = 175`, `166.67 MHz`)
- **Reset:** `RESET_CEC = 89` (`amlogic,meson-s4-reset.h`)
- **Verified Android live dump (`CLKCTRL_CECB_CTRL0/1`):** `0xd02db2dc` / `0x0000a007` (exact match to `s4_32k_div_table`); `GEN_CNTL = 0x0000710a`; `INTR_MASKN = 0x3f`; `CEC_CTRL2 = 0x08` (`RISE_DEL_MAX = 8`).

## 3. Build Config Note
Keep `scripts/07_build_kernel_from_source.sh` non-interactive (`olddefconfig`) and run with `scripts/01_build_artifacts.py` to repack `ANDROID! v2` + 5 zero-dep USB modules (`phy-meson-g12a-usb2.ko`, `phy-meson-g12a-usb3-pcie.ko`, `dwc3.ko`, `dwc3-meson-g12a.ko`, `uas.ko`).
