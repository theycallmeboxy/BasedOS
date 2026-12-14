################################################################################
#
# basedos-librga: Rockchip's librga 1.10.5, what the RGA turns the panel's picture with
#
################################################################################

# Rockchip's open source librga (JeffyCN/mirrors linux-rga-multi, Apache-2.0), at 1.10.5: the
# stock image's librga is 1.3.2, older than the RK3576, and the kernel's RGA driver (multicore
# v1.3.9) rejects its requests ("invalid setting core by user"). Programs don't link it:
# libbasedos_drm_rotate (basedos-drm-rotate) loads librga.so.1 at run time, and compiles against
# the headers, which go to the staging directory.
BASEDOS_LIBRGA_VERSION = 57a1067a246c71fa6c9a355d1668884fda155dd5
BASEDOS_LIBRGA_SITE = $(call github,JeffyCN,mirrors,$(BASEDOS_LIBRGA_VERSION))
BASEDOS_LIBRGA_LICENSE = Apache-2.0
BASEDOS_LIBRGA_LICENSE_FILES = COPYING
BASEDOS_LIBRGA_INSTALL_STAGING = YES

# The options tools/sdl2/build.sh used to build it with.
BASEDOS_LIBRGA_CONF_OPTS = -DCMAKE_BUILD_TARGET=buildroot -DRGA_SOURCE_CODE_TYPE=cpp \
	-DBUILD_WITH_VERSION=true -DRGA_SAMPLES_ENABLE=false

# Its sample program (CMakeLists.txt turns the samples on whatever RGA_SAMPLES_ENABLE says) isn't
# wanted on the target.
define BASEDOS_LIBRGA_REMOVE_SAMPLE
	rm -f $(TARGET_DIR)/usr/bin/rgaImDemo
endef
BASEDOS_LIBRGA_POST_INSTALL_TARGET_HOOKS += BASEDOS_LIBRGA_REMOVE_SAMPLE

$(eval $(cmake-package))
