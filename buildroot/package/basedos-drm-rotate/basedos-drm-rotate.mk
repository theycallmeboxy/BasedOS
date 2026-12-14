################################################################################
#
# basedos-drm-rotate: libbasedos_drm_rotate.so, preloaded into every program, turns the portrait panel's picture
#
################################################################################

BASEDOS_DRM_ROTATE_VERSION = 1
BASEDOS_DRM_ROTATE_SITE = $(BR2_EXTERNAL_BASEDOS_PATH)/package/basedos-drm-rotate/src
BASEDOS_DRM_ROTATE_SITE_METHOD = local
BASEDOS_DRM_ROTATE_LICENSE = MIT

# The library loads librga.so.1 with dlopen (BasedOS's, built by basedos-librga), so it needs
# only libc: nothing to link against. It is compiled against librga's public headers, which fix
# the layout of rga_info_t (basedos-librga, which installs them to the staging directory), and
# librga itself, from the same package, is what the image ships.
BASEDOS_DRM_ROTATE_DEPENDENCIES = basedos-librga

# -z defs: no undefined symbol, so no call into librga that the loader would have to resolve (it
# would make librga a needed library). The last steps fail the build if the library needs any
# library but libc (and the loader, which any library with thread-local data names), or if it
# doesn't export ioctl.
define BASEDOS_DRM_ROTATE_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) -Wall -Wextra -Wno-unused-parameter -fPIC -shared \
		-Wl,-Bsymbolic -Wl,-z,defs $(TARGET_LDFLAGS) \
		-o $(@D)/libbasedos_drm_rotate.so $(@D)/drm_rotate.c
	needed=$$($(TARGET_CROSS)readelf -d $(@D)/libbasedos_drm_rotate.so | \
		sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | grep -v '^libc\.so\.6$$\|^ld-linux' || true); \
	[ -z "$$needed" ] || { echo "libbasedos_drm_rotate.so needs more than libc: $$needed" >&2; exit 1; }
	$(TARGET_CROSS)nm -D --defined-only $(@D)/libbasedos_drm_rotate.so | grep -q " T ioctl$$" || \
		{ echo "libbasedos_drm_rotate.so does not export ioctl" >&2; exit 1; }
endef

define BASEDOS_DRM_ROTATE_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/libbasedos_drm_rotate.so $(TARGET_DIR)/usr/lib/libbasedos_drm_rotate.so
endef

$(eval $(generic-package))
