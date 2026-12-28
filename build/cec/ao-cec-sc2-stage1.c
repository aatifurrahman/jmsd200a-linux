// SPDX-License-Identifier: GPL-2.0-only
/*
 * Stage 1 clock-only probe for Amlogic SC2 (S905X4) HDMI-CEC (CEC-B).
 *
 * Strictly zero MMIO access to 0xfe044000: enables pclk (CLKID_CEC) and
 * core (CLKID_CECB_32K_CLKOUT), logs measured rates, deasserts optional
 * reset (RESET_CEC), and returns.
 */
#include <linux/clk.h>
#include <linux/device.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/reset.h>

struct sc2_cec_s1 {
	struct clk *core;
	struct clk *pclk;
};

static int sc2_cec_s1_probe(struct platform_device *pdev)
{
	struct sc2_cec_s1 *s;
	int ret;

	s = devm_kzalloc(&pdev->dev, sizeof(*s), GFP_KERNEL);
	if (!s)
		return -ENOMEM;

	s->pclk = devm_clk_get(&pdev->dev, "pclk");
	if (IS_ERR(s->pclk))
		return dev_err_probe(&pdev->dev, PTR_ERR(s->pclk),
				     "stage1: failed to get pclk\n");

	s->core = devm_clk_get(&pdev->dev, "core");
	if (IS_ERR(s->core))
		return dev_err_probe(&pdev->dev, PTR_ERR(s->core),
				     "stage1: failed to get core clk\n");

	ret = clk_prepare_enable(s->pclk);
	if (ret) {
		dev_err(&pdev->dev, "stage1: pclk enable failed: %d\n", ret);
		return ret;
	}

	ret = clk_prepare_enable(s->core);
	if (ret) {
		dev_err(&pdev->dev, "stage1: core clk enable failed: %d\n", ret);
		clk_disable_unprepare(s->pclk);
		return ret;
	}

	ret = device_reset_optional(&pdev->dev);
	if (ret) {
		dev_err(&pdev->dev, "stage1: reset failed: %d\n", ret);
		clk_disable_unprepare(s->core);
		clk_disable_unprepare(s->pclk);
		return ret;
	}

	platform_set_drvdata(pdev, s);
	dev_info(&pdev->dev,
		 "stage1 OK (no MMIO touched): pclk=%lu Hz core=%lu Hz\n",
		 clk_get_rate(s->pclk), clk_get_rate(s->core));
	return 0;
}

static void sc2_cec_s1_remove(struct platform_device *pdev)
{
	struct sc2_cec_s1 *s = platform_get_drvdata(pdev);

	clk_disable_unprepare(s->core);
	clk_disable_unprepare(s->pclk);
	dev_info(&pdev->dev, "stage1 removed\n");
}

static const struct of_device_id sc2_cec_s1_of_match[] = {
	{ .compatible = "amlogic,meson-sc2-ao-cec" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, sc2_cec_s1_of_match);

static struct platform_driver sc2_cec_s1_driver = {
	.probe = sc2_cec_s1_probe,
	.remove = sc2_cec_s1_remove,
	.driver = {
		.name = "sc2-ao-cec-s1",
		.of_match_table = sc2_cec_s1_of_match,
	},
};
module_platform_driver(sc2_cec_s1_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("SC2 AO-CEC-B Stage 1 clock-only probe");
