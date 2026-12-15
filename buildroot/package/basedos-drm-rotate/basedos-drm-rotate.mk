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
# libdrm and host-patchelf are for the libdrm step at the end of this file.
BASEDOS_DRM_ROTATE_DEPENDENCIES = basedos-librga libdrm host-patchelf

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

# Programs that dlopen libdrm with RTLD_DEEPBIND (PortMaster's Weston pack, Crusty's libcrusty.so)
# make libdrm's own ioctl bind straight to libc, past the preloaded library, so the picture would
# draw sideways. So libdrm itself is made to need libbasedos_drm_rotate.so, first in its NEEDED
# list: the loader reuses the preloaded copy (one per process, so one turn only), and libdrm's
# deepbind scope finds the library's ioctl before libc's. A finalize hook, not a hook of this
# package: it runs at the end of every build, after libdrm is installed, also when only libdrm was
# reinstalled. A libdrm that already has the entry is left alone, and the build fails if the
# library isn't the first (and only) entry for it afterwards.
ifeq ($(BR2_PACKAGE_BASEDOS_DRM_ROTATE),y)
define BASEDOS_DRM_ROTATE_PATCH_LIBDRM
	f=$$(readlink -f $(TARGET_DIR)/usr/lib/libdrm.so.2) && [ -f "$$f" ] || \
		{ echo "no libdrm.so.2 in the target" >&2; exit 1; }; \
	first() { $(TARGET_CROSS)readelf -d "$$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | head -n 1; }; \
	[ "$$(first)" = libbasedos_drm_rotate.so ] || \
		$(HOST_DIR)/bin/patchelf --add-needed libbasedos_drm_rotate.so "$$f"; \
	[ "$$(first)" = libbasedos_drm_rotate.so ] || \
		{ echo "libdrm.so.2 does not need libbasedos_drm_rotate.so first" >&2; exit 1; }; \
	[ "$$($(TARGET_CROSS)readelf -d "$$f" | grep -c 'NEEDED.*libbasedos_drm_rotate\.so')" = 1 ] || \
		{ echo "libdrm.so.2 names libbasedos_drm_rotate.so more than once" >&2; exit 1; }
endef
TARGET_FINALIZE_HOOKS += BASEDOS_DRM_ROTATE_PATCH_LIBDRM
endif
