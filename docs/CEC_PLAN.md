# JMSD200A HDMI-CEC plan (SC2 / S905X4)

## Agent rules

- Audit first. Stop at each gate, report the evidence, wait for approval.
- No `devmem` or raw MMIO at `0xfe044000`. All access goes through the driver.
- Obey every forbidden partition and hardware rule in `BOARD_HANDOVER.md`.
- Keep Android as default boot. Load the CEC module by hand only: `modprobe.blacklist=ao_cec_g12a`.
- Keep a serial console (921600) open for every first-time step.
- License: the kernel stays GPL-2.0. Use the vendor driver as a register reference; don't paste it in.

## Findings from source (verify in gate 0)

### 1. CEC-B registers sit 0x38 higher than mainline expects

Vendor SC2 table (`CoreELEC/common_drivers`, `drivers/media/cec/hdmi_aocec_api.c`, `cec_reg_group_a1`):

| Register   | Mainline g12a offset | SC2 offset |
| ---------- | -------------------- | ---------- |
| GEN_CNTL   | 0x08                 | 0x40       |
| RW         | 0x0c                 | 0x44       |
| INTR_MASKN | 0x10                 | 0x48       |
| INTR_CLR   | 0x14                 | 0x4c       |
| INTR_STAT  | 0x18                 | 0x50       |

On SC2, offsets from 0x00 belong to the CEC-A block. An unmodified mainline driver writes to the wrong registers.

### 2. The 32 kHz clock already exists in the clock driver

`drivers/clk/meson/s4-peripherals.c` (also matches `amlogic,sc2-peripherals-clkc`) provides `CLKID_CECB_32K_CLKOUT` (21) from `CECB_CTRL0/1`. The bus gate is `CLKID_CEC` (175). Do not write a new clock. Skip the driver's internal dual-divider on SC2.

### 3. Other facts

- IRQ: SPI 180 is CEC-B, SPI 179 is CEC-A. Use 180, edge rising.
- Pin: GPIOH_3, `cec_b`, mux 5 (from the stock DTB).
- The fork's `meson_encoder_hdmi.c` already registers a CEC notifier and sets the physical address from EDID.
- Fork `defconfig` has `CONFIG_CEC_MESON_G12A_AO=m`. Check the running config.
- The LKML "enable the controller clock at probe" patch changes `ao-cec.c` (CEC-A), not `ao-cec-g12a.c`. Borrow the ordering idea only.
- I found no SC2 CEC node in the fork's `sc2-v7.3.9` branch `meson-sc2.dtsi`, and its g12a driver has no SC2 support.

## Changes

### Driver: `drivers/media/cec/platform/meson/ao-cec-g12a.c`

1. Add compatible `amlogic,meson-sc2-ao-cec` with match data: `reg_off = 0x38`, `ext_clk = true`, `ctrl2_setup = true`.
2. After ioremap: `base += reg_off`.
3. If `ext_clk`: get `core` and `pclk` clocks, `clk_set_rate(core, 32768)`, enable both. Skip `setup_clk()` and the `oscin` request.
4. Get the optional reset (`RESET_CEC`, 89) as the driver already does.
5. Before `cec_register_adapter()`: pulse reset, set SYS_CLK_EN and gated clock mode, leave reset released. Delete the RESET write after registration.
6. Request the IRQ after clocks and hardware are ready.

### DT (binding update too)

```dts
cec: cec@fe044000 {
    compatible = "amlogic,meson-sc2-ao-cec";
    reg = <0x0 0xfe044000 0x0 0x100>;
    interrupts = <GIC_SPI 180 IRQ_TYPE_EDGE_RISING>;
    clocks = <&clkc_periphs CLKID_CECB_32K_CLKOUT>,
             <&clkc_periphs CLKID_CEC>;
    clock-names = "core", "pclk";
    resets = <&reset RESET_CEC>;
    hdmi-phandle = <&hdmi_tx>;
    pinctrl-names = "default";
    pinctrl-0 = <&cec_b_h_pins>;
    status = "okay";
};
```

Add `cec_b_h_pins` with `AML_PINMUX(AMLOGIC_GPIO_H, 3, 5)`; copy bias settings from the stock DTB. Match the bus address format to the surrounding nodes.

## Stages and gates

| Stage         | Do                                                                                                | Pass only if                                            |
| ------------- | ------------------------------------------------------------------------------------------------- | ------------------------------------------------------- |
| 0. Audit      | Decompile stock `vendor_boot_b` DTB; check `/proc/config.gz`, `clk_summary`; enable CEC on the TV | Findings above confirmed                                |
| 1. Clock only | Probe enables clocks and reset, then returns before any CEC register access                       | `cecb_32k_clkout` is enabled at about 32768 Hz; no hang |
| 2. Read only  | Read GEN_CNTL and INTR_STAT once through regmap                                                   | Reads return; no hang                                   |
| 3. Full probe | Register adapter                                                                                  | `/dev/cec0` exists; physical address is not `f.f.f.f`   |
| 4. Traffic    | Commands below                                                                                    | TV answers; IRQ count rises                             |
| 5. Persist    | Remove blacklist; add `CONFIG_MEDIA_CEC_RC=y` for TV remote keys                                  | Survives 10 boots and HDMI replug                       |

```bash
sudo apt install v4l-utils
sudo modprobe ao_cec_g12a
cec-ctl -d0 --playback
cec-ctl -d0 --show-topology
cec-ctl -d0 --to 0 --image-view-on
cec-ctl -d0 -M          # monitor, then press TV remote keys
cec-compliance -d0
grep -i cec /proc/interrupts
```

## If it fails

| Symptom                          | Check                                                             |
| -------------------------------- | ----------------------------------------------------------------- |
| Hang at stage 2                  | Bus gate, reset state, clock mode. Power-cycle returns to Android |
| Clock rate wrong                 | Parent selection and divider in `clk_summary`                     |
| Every transmit times out, no IRQ | IRQ number and INTR_MASKN                                         |
| Every transmit NACKs             | Pinmux, TV CEC setting, logical address                           |
| Arbitration errors               | CTRL2 rise delay: mainline uses 2, vendor uses 8                  |
| Physical address `f.f.f.f`       | `hdmi-phandle`, EDID read, notifier                               |

## Out of scope

Wake from standby over CEC. The vendor stack involves firmware through a mailbox, and suspend is not working yet.
