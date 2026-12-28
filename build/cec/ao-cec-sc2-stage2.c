// SPDX-License-Identifier: GPL-2.0-only
/*
 * Stage 2 read-only regmap probe for Amlogic SC2 (S905X4) HDMI-CEC (CEC-B).
 *
 * Enables pclk (CLKID_CEC) and core (CLKID_CECB_32K_CLKOUT), deasserts
 * RESET_CEC, maps 0xfe044000 + 0x38 via regmap, performs exactly TWO
 * read-only accesses (GEN_CNTL at +0x40, INTR_STAT at +0x50), logs them,
 * and returns. Zero register writes.
 */
#include <linux/clk.h>
#include <linux/device.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/reset.h>

#define SC2_CECB_REG_OFF	0x38
#define CECB_GEN_CNTL_REG	0x08
#define CECB_INTR_STAT_REG	0x18

static const struct regmap_config sc2_cec_s2_regmap_conf = {
	.reg_bits = 8,
	.val_bits = 32,
	.reg_stride = 4,
	.max_register = CECB_INTR_STAT_REG,
};

struct sc2_cec_s2 {
	struct clk *core;
	struct clk *pclk;
	struct regmap *regmap;
};

static int sc2_cec_s2_probe(struct platform_device *pdev)
{
	struct sc2_cec_s2 *s;
	void __iomem *base;
	u32 gen_cntl = 0, intr_stat = 0;
	int ret;

	s = devm_kzalloc(&pdev->dev, sizeof(*s), GFP_KERNEL);
	if (!s)
		return -ENOMEM;

	base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(base))
		return PTR_ERR(base);

	s->pclk = devm_clk_get(&pdev->dev, "pclk");
	if (IS_ERR(s->pclk))
		return dev_err_probe(&pdev->dev, PTR_ERR(s->pclk),
				     "stage2: failed to get pclk\n");

	s->core = devm_clk_get(&pdev->dev, "core");
	if (IS_ERR(s->core))
		return dev_err_probe(&pdev->dev, PTR_ERR(s->core),
				     "stage2: failed to get core clk\n");

	ret = clk_prepare_enable(s->pclk);
	if (ret)
		return ret;

	ret = clk_prepare_enable(s->core);
	if (ret)
		goto err_pclk;

	ret = device_reset_optional(&pdev->dev);
	if (ret)
		goto err_core;

	s->regmap = devm_regmap_init_mmio(&pdev->dev, base + SC2_CECB_REG_OFF,
					  &sc2_cec_s2_regmap_conf);
	if (IS_ERR(s->regmap)) {
		ret = PTR_ERR(s->regmap);
		goto err_core;
	}

	ret = regmap_read(s->regmap, CECB_GEN_CNTL_REG, &gen_cntl);
	if (ret) {
		dev_err(&pdev->dev, "stage2: GEN_CNTL read err=%d\n", ret);
		goto err_core;
	}

	ret = regmap_read(s->regmap, CECB_INTR_STAT_REG, &intr_stat);
	if (ret) {
		dev_err(&pdev->dev, "stage2: INTR_STAT read err=%d\n", ret);
		goto err_core;
	}

	platform_set_drvdata(pdev, s);
	dev_info(&pdev->dev,
		 "stage2 OK (read-only): pclk=%lu core=%lu GEN_CNTL(+0x40)=0x%08x INTR_STAT(+0x50)=0x%08x\n",
		 clk_get_rate(s->pclk), clk_get_rate(s->core),
		 gen_cntl, intr_stat);
	return 0;

err_core:
	clk_disable_unprepare(s->core);
err_pclk:
	clk_disable_unprepare(s->pclk);
	return ret;
}

static void sc2_cec_s2_remove(struct platform_device *pdev)
{
	struct sc2_cec_s2 *s = platform_get_drvdata(pdev);

	clk_disable_unprepare(s->core);
	clk_disable_unprepare(s->pclk);
	dev_info(&pdev->dev, "stage2 removed\n");
}

static const struct of_device_id sc2_cec_s2_of_match[] = {
	{ .compatible = "amlogic,meson-sc2-ao-cec" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, sc2_cec_s2_of_match);

static struct platform_driver sc2_cec_s2_driver = {
	.probe = sc2_cec_s2_probe,
	.remove = sc2_cec_s2_remove,
	.driver = {
		.name = "sc2-ao-cec-s2",
		.of_match_table = sc2_cec_s2_of_match,
	},
};
module_platform_driver(sc2_cec_s2_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("SC2 AO-CEC-B Stage 2 read-only regmap probe");
