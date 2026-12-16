# Out-of-tree module for the 350H Ultra's stock kernel; tools/wsl/build-panel-module.sh builds it.
# SPDX-License-Identifier: GPL-2.0
obj-m += basedos_panel.o

KDIR ?= /lib/modules/$(shell uname -r)/build

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
