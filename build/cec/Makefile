# SPDX-License-Identifier: GPL-2.0-only
obj-m += ao-cec-sc2-stage1.o
obj-m += ao-cec-sc2-stage2.o
obj-m += ao-cec-g12a-sc2.o

KDIR ?= $(CURDIR)/../../out/kbuild-b3

all:
	$(MAKE) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -C $(KDIR) M=$(CURDIR) clean
