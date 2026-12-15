/*
 * basedos_drm_rotate: turns the picture for any KMS program, below libdrm.
 *
 * The 350H Ultra's panel is 1440x1600 portrait and is held as 1600x1440 landscape. Programs
 * that set the screen up themselves (PPSSPP, SDL, RetroArch, spruce's menu, DSperate ...) have
 * to be shown a landscape screen and have every frame turned before scanout. This library does
 * that for all of them at once, so no program needs a patch of its own.
 *
 * It is loaded through /etc/ld.so.preload and wraps libc's ioctl(). Only a few DRM ioctls on a
 * primary DRM node are looked at; everything else goes straight to the real ioctl().
 *   - GETCONNECTOR / GETCRTC: the panel's mode (the portrait mode of the DSI connector) is
 *     shown with its two axes swapped.
 *   - SET_CLIENT_CAP: the atomic capability is refused, so programs fall back to the legacy
 *     SetCrtc / PageFlip calls, which are the ones followed here.
 *   - ADDFB / ADDFB2 / RMFB: the program's framebuffers are tracked (size, pitch, format and a
 *     dma-buf of the buffer, which is what the RGA reads).
 *   - SETCRTC / PAGE_FLIP of a landscape framebuffer: the RGA turns it into one of our own
 *     portrait buffers (three per DRM descriptor, taken in turn) and that one is scanned out.
 * The program never learns of the swap: GETCRTC reports its own mode and framebuffer back.
 *
 * It costs nothing for programs that do not use the display. It links only libc, has no
 * constructor, reads its settings on the first mode-setting ioctl, and loads librga.so.1 (with
 * dlopen) only when a program first touches the display. Before it swaps anything it proves
 * the chain works: it finds the portrait DSI panel, loads librga, and makes one real RGA turn
 * into a buffer of its own. If any step fails the library stays inert for the life of the
 * process (no swap, no atomic refusal) and the program sees the real portrait panel.
 *
 * Once the swap is on, a frame that cannot be turned (format, modifier, offset, size, a dead
 * buffer, a failed blit) is never handed to the kernel with the portrait mode; the call fails
 * with EINVAL and the reason is logged once.
 *
 * The Mali driver puts no fences on its buffers, so before each turn the program's GL work is
 * waited for with glFinish (found in whatever GL the program loaded).
 *
 * A signal handler may call ioctl() while the interrupted call is inside this library (SDL and
 * RetroArch restore the CRTC that way). A per-thread flag marks "inside"; a nested call never
 * takes a lock or touches the tables, so it cannot wait on a lock its own thread holds. It does
 * the translations that need only values fixed at start-up: a SETCRTC with the shown mode gets
 * the panel's real mode, and a GETCONNECTOR / GETCRTC result is shown swapped. It cannot turn a
 * frame, so a SETCRTC with a landscape framebuffer from a handler is refused by the kernel (never
 * shown with landscape timings).
 *
 * Handled calls run with thread cancellation disabled, so a cancelled thread cannot be left
 * holding a lock inside a close() or a log write.
 *
 * Limits: the legacy API only, 32-bit XRGB/ARGB framebuffers of exactly the shown size, one
 * portrait panel. A SETCRTC whose mode has the shown size on the panel's connector gets the
 * panel's real mode, even if its timings were adjusted; a PAGE_FLIP of a tracked landscape
 * framebuffer is turned whether or not this process set the mode. A thread that is left in the
 * middle of a handled call without returning (longjmp or siglongjmp out of a signal handler that
 * interrupted it) stays marked "inside": for that thread the library only does the stateless
 * translations above, it turns no frames, and the lock may stay held for other threads. Programs that set the CRTC once with a CPU-drawn buffer and never flip show
 * only that first frame. SETPLANE, the hardware cursor, DIRTYFB and GETFB are passed through
 * untouched. A program that requires the atomic API cannot run. When the thread that flips has
 * no GL context current (Vulkan renderers, a separate flip thread) there is no wait for the GPU.
 *
 * A library loaded with RTLD_DEEPBIND (PortMaster's Weston pack loads libdrm that way) binds its
 * own ioctl calls to libc, past this preloaded library. So the image's libdrm.so.2 is edited at
 * build time to need this library first (basedos-drm-rotate.mk): the loader reuses the preloaded
 * copy, and libdrm's scope finds this ioctl before libc's. A deepbound library that is not libdrm
 * and calls ioctl itself is not covered.
 *
 * Environment (ignored for set-id programs):
 *   BASEDOS_DRM_ROTATE_DISABLE=1  pass everything through, change nothing
 *   BASEDOS_DRM_ROTATE=cw|ccw     which way a landscape frame is turned onto the panel
 *                                 (default ccw: the 350H Ultra, as the SDL2 patch's RGA ROT_270)
 *   BASEDOS_DRM_ROTATE_LOG=file   what the library does, one line per event, appended to file
 *                                 (opened and closed for each line: programs close descriptors
 *                                 they do not know)
 *   BASEDOS_DRM_ROTATE_STATS=1    the turn's time every 300 frames, in the log
 *
 * Copyright (c) 2026 theycallmeboxy. MIT License (the repository's LICENSE).
 */
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/auxv.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <RgaApi.h>

#if defined(__aarch64__)
#define RGA_PATH "/usr/lib/librga.so.1"
#elif defined(__arm__)
#define RGA_PATH "/usr/lib32/librga.so.1"
#else
#define RGA_PATH "librga.so.1"
#endif

#define NOUT 3          /* our scanout buffers per DRM descriptor */
#define MAXSETS 4       /* DRM descriptors we keep buffers for */
#define MAXFB 64        /* framebuffers tracked */
#define MAXCRTC 8       /* CRTCs shown turned */
#define STATS_EVERY 300
#define FD_SCAN 1024    /* descriptors looked at to find the one librga opens */

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;         /* the tables below */
static pthread_mutex_t decide_lock = PTHREAD_MUTEX_INITIALIZER;  /* one decision at a time */
static pthread_mutex_t rga_lock = PTHREAD_MUTEX_INITIALIZER;     /* loading librga */
static pthread_mutex_t gl_lock = PTHREAD_MUTEX_INITIALIZER;      /* finding the GL symbols */
static __thread int in_wrapper __attribute__((tls_model("initial-exec")));

static int (*real_ioctl)(int, unsigned long, ...);

/* ---- Settings and logging ----------------------------------------------------------------- */

static int cfg_ready, disabled, stats_on, rot_cw;
static char log_path[256];

static void say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
/* Every call into this file from a handled ioctl runs with cancellation disabled (see ioctl()), so
 * the open/write/close here cannot be a cancellation point that leaves a lock held. */
static void say(const char *fmt, ...)
{
	if (!log_path[0])
		return;
	char buf[320];
	int n = snprintf(buf, sizeof(buf), "basedos-drm-rotate[%d]: ", (int)getpid());
	va_list ap;
	va_start(ap, fmt);
	n += vsnprintf(buf + n, sizeof(buf) - n, fmt, ap);
	va_end(ap);
	if (n > (int)sizeof(buf) - 2)
		n = sizeof(buf) - 2;
	buf[n++] = '\n';
	int fd = open(log_path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
	if (fd >= 0) {
		if (write(fd, buf, n) < 0) { /* nothing to be done */ }
		close(fd);
	}
}

/* Reasons a frame cannot be turned; each is logged once. */
enum { OK = 0, C_FORMAT, C_MODIFIER, C_OFFSET, C_EXPORT, C_UNKNOWN, C_STALE, C_BUFFERS, C_BLIT, C_NCAUSE };
static const char *const cause_text[C_NCAUSE] = {
	"", "format is not XRGB8888/ARGB8888", "framebuffer has a format modifier", "framebuffer plane offset is not 0",
	"no dma-buf for the framebuffer", "framebuffer is unknown or not the shown size",
	"framebuffer's dma-buf is gone", "our output buffers are not available", "RGA blit failed",
};
static unsigned cause_seen;

static void fail_once(int cause)
{
	unsigned bit = 1u << cause;
	if (!(__atomic_fetch_or(&cause_seen, bit, __ATOMIC_RELAXED) & bit))
		say("frame not turned, call fails with EINVAL: %s", cause_text[cause]);
}

static int truthy(const char *v)
{
	return v && *v && strcmp(v, "0") != 0;
}

static void atfork_child(void);

static void settings(void)
{
	if (__atomic_load_n(&cfg_ready, __ATOMIC_ACQUIRE))
		return;
	pthread_mutex_lock(&lock);
	if (!cfg_ready) {
		if (!getauxval(AT_SECURE)) {   /* a set-id program is not steered by its environment */
			const char *v = getenv("BASEDOS_DRM_ROTATE_LOG");
			if (v && *v && strlen(v) < sizeof(log_path))
				strcpy(log_path, v);
			disabled = truthy(getenv("BASEDOS_DRM_ROTATE_DISABLE"));
			stats_on = truthy(getenv("BASEDOS_DRM_ROTATE_STATS"));
			v = getenv("BASEDOS_DRM_ROTATE");
			rot_cw = v && strcmp(v, "cw") == 0;
		}
		pthread_atfork(NULL, NULL, atfork_child);
		if (disabled)
			say("disabled by BASEDOS_DRM_ROTATE_DISABLE");
		__atomic_store_n(&cfg_ready, 1, __ATOMIC_RELEASE);
	}
	pthread_mutex_unlock(&lock);
}

static double now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static int real_call(int fd, unsigned long req, void *arg)
{
	if (real_ioctl)
		return real_ioctl(fd, req, arg);
	return (int)syscall(SYS_ioctl, fd, req, arg);
}

static void real_resolve(void)
{
	if (!real_ioctl)
		real_ioctl = (int (*)(int, unsigned long, ...))dlsym(RTLD_NEXT, "ioctl");
}

/* ---- Descriptors we hold: dma-bufs ------------------------------------------------------------ */

/* A dma-buf descriptor with the identity it had when we made it. If the program closes
 * descriptors it does not know, the number may be reused; then it is forgotten, never closed. */
struct dmaref { int fd; dev_t dev; ino_t ino; };

static void dma_none(struct dmaref *r)
{
	r->fd = -1; r->dev = 0; r->ino = 0;
}

static int dma_ok(const struct dmaref *r)
{
	struct stat st;
	return r->fd >= 0 && fstat(r->fd, &st) == 0 && st.st_dev == r->dev && st.st_ino == r->ino;
}

static void dma_close(struct dmaref *r)
{
	if (dma_ok(r))
		close(r->fd);
	dma_none(r);
}

static int dma_export(int drmfd, uint32_t handle, struct dmaref *r)
{
	struct drm_prime_handle ph = { .handle = handle, .flags = DRM_CLOEXEC | DRM_RDWR, .fd = -1 };
	struct stat st;
	dma_none(r);
	if (real_call(drmfd, DRM_IOCTL_PRIME_HANDLE_TO_FD, &ph) < 0)
		return -1;
	if (fstat(ph.fd, &st) < 0) {
		close(ph.fd);
		return -1;
	}
	r->fd = ph.fd; r->dev = st.st_dev; r->ino = st.st_ino;
	return 0;
}

/* Is this a primary DRM node (the only kind that sets modes)? Also gives the device number. */
static int drm_node(int fd, dev_t *rdev)
{
	struct stat st;
	if (fstat(fd, &st) < 0 || !S_ISCHR(st.st_mode) || major(st.st_rdev) != 226 || minor(st.st_rdev) >= 64)
		return 0;
	*rdev = st.st_rdev;
	return 1;
}

/* ---- The panel and its modes ------------------------------------------------------------------ */

static uint32_t pw, ph, panel_conn;              /* the panel's own size and connector; set once */
static struct drm_mode_modeinfo panel_mode, shown_mode;

/* The same mode, with its two axes swapped (either way: the swap is its own inverse). */
static void swap_mode(struct drm_mode_modeinfo *m)
{
	struct drm_mode_modeinfo r = *m;
	m->hdisplay = r.vdisplay; m->hsync_start = r.vsync_start; m->hsync_end = r.vsync_end; m->htotal = r.vtotal;
	m->vdisplay = r.hdisplay; m->vsync_start = r.hsync_start; m->vsync_end = r.hsync_end; m->vtotal = r.htotal;
	snprintf(m->name, sizeof(m->name), "%ux%u", m->hdisplay, m->vdisplay);
}

static int same_timing(const struct drm_mode_modeinfo *a, const struct drm_mode_modeinfo *b)
{
	return a->clock == b->clock && a->flags == b->flags && a->vrefresh == b->vrefresh &&
	       a->hdisplay == b->hdisplay && a->hsync_start == b->hsync_start && a->hsync_end == b->hsync_end &&
	       a->htotal == b->htotal && a->vdisplay == b->vdisplay && a->vsync_start == b->vsync_start &&
	       a->vsync_end == b->vsync_end && a->vtotal == b->vtotal;
}

/* Find the portrait mode of the DSI connector (asking the kernel directly). */
static int probe_panel(int fd)
{
	struct drm_mode_card_res res;
	uint32_t ids[16];
	memset(&res, 0, sizeof(res));
	if (real_call(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0)
		return 0;
	uint32_t n = res.count_connectors < 16 ? res.count_connectors : 16;
	memset(&res, 0, sizeof(res));
	res.connector_id_ptr = (uintptr_t)ids;
	res.count_connectors = n;
	if (n == 0 || real_call(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0)
		return 0;
	for (uint32_t i = 0; i < n && i < res.count_connectors; i++) {
		struct drm_mode_get_connector c;
		struct drm_mode_modeinfo modes[32];
		memset(&c, 0, sizeof(c));
		c.connector_id = ids[i];
		if (real_call(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) < 0 || c.connector_type != DRM_MODE_CONNECTOR_DSI ||
		    c.count_modes == 0 || c.count_modes > 32)
			continue;
		uint32_t cid = c.connector_id, count = c.count_modes;
		memset(&c, 0, sizeof(c));
		c.connector_id = cid;
		c.count_modes = count;
		c.modes_ptr = (uintptr_t)modes;
		if (real_call(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) < 0 || c.count_modes > count)
			continue;
		for (uint32_t j = 0; j < c.count_modes; j++) {
			if (modes[j].vdisplay <= modes[j].hdisplay)
				continue;
			panel_mode = modes[j];
			shown_mode = modes[j];
			swap_mode(&shown_mode);
			panel_conn = cid;
			pw = panel_mode.hdisplay; ph = panel_mode.vdisplay;
			say("panel %ux%u on connector %u, shown as %ux%u", pw, ph, cid, ph, pw);
			return 1;
		}
	}
	return 0;
}

/* ---- The RGA ---------------------------------------------------------------------------------- */

static int rga_loaded;                                   /* 0 not tried, 1 usable, -1 not */
static int (*p_init)(void);
static int (*p_blit)(rga_info_t *, rga_info_t *, rga_info_t *);

/* The descriptors open now, as a bitmap; used to find the one librga opens. */
static void fd_snapshot(unsigned char *map)
{
	memset(map, 0, FD_SCAN / 8);
	for (int i = 0; i < FD_SCAN; i++)
		if (fcntl(i, F_GETFD) >= 0)
			map[i / 8] |= 1 << (i % 8);
}

static int rga_load(void)
{
	pthread_mutex_lock(&rga_lock);
	if (!rga_loaded) {
		rga_loaded = -1;
		if (access("/dev/rga", R_OK | W_OK) != 0) {
			say("no /dev/rga: nothing is turned, the program sees the real panel");
		} else {
			void *h = dlopen(RGA_PATH, RTLD_NOW | RTLD_LOCAL);
			if (!h)
				h = dlopen("librga.so.1", RTLD_NOW | RTLD_LOCAL);
			if (!h) {
				say("librga.so.1 not loadable: nothing is turned (%s)", dlerror());
			} else {
				p_init = (int (*)(void))dlsym(h, "c_RkRgaInit");
				p_blit = (int (*)(rga_info_t *, rga_info_t *, rga_info_t *))dlsym(h, "c_RkRgaBlit");
				if (!p_init || !p_blit) {
					say("librga lacks c_RkRgaInit/c_RkRgaBlit: nothing is turned");
				} else {
					unsigned char before[FD_SCAN / 8], after[FD_SCAN / 8];
					fd_snapshot(before);
					int r = p_init();
					fd_snapshot(after);
					if (r < 0) {
						say("RGA init failed: nothing is turned");
					} else {
						/* librga keeps /dev/rga open; keep that descriptor out of children */
						for (int i = 3; i < FD_SCAN; i++) {
							char p[32], t[16];
							if ((before[i / 8] >> (i % 8)) & 1 || !((after[i / 8] >> (i % 8)) & 1))
								continue;
							snprintf(p, sizeof(p), "/proc/self/fd/%d", i);
							ssize_t n = readlink(p, t, sizeof(t) - 1);
							int fl = fcntl(i, F_GETFD);
							if (n == 8 && !memcmp(t, "/dev/rga", 8) && fl >= 0 && !(fl & FD_CLOEXEC))
								fcntl(i, F_SETFD, fl | FD_CLOEXEC);
						}
						rga_loaded = 1;
					}
				}
			}
		}
	}
	int ok = rga_loaded > 0;
	pthread_mutex_unlock(&rga_lock);
	return ok;
}

/* One RGA turn from a dma-buf of the shown size into a dma-buf of the panel's size. */
static int rga_turn(int src_dma, uint32_t sw, uint32_t sh, uint32_t src_pitch, int dst_dma)
{
	rga_info_t src, dst;
	memset(&src, 0, sizeof(src));
	memset(&dst, 0, sizeof(dst));
	src.fd = src_dma; src.mmuFlag = 1;
	src.rotation = rot_cw ? HAL_TRANSFORM_ROT_90 : HAL_TRANSFORM_ROT_270;
	rga_set_rect(&src.rect, 0, 0, sw, sh, src_pitch / 4, sh, RK_FORMAT_BGRA_8888);
	dst.fd = dst_dma; dst.mmuFlag = 1;
	rga_set_rect(&dst.rect, 0, 0, pw, ph, pw, ph, RK_FORMAT_BGRA_8888);
	return p_blit(&src, &dst, NULL);
}

/* ---- Our scanout buffers ---------------------------------------------------------------------- */

struct outset {
	int fd;                        /* the DRM descriptor these belong to; -1: free */
	int bad;                       /* making them failed: countdown of attempts before trying again */
	unsigned next;
	uint32_t fb[NOUT], handle[NOUT];
	uint32_t prog[NOUT];           /* the program's fb currently shown through each buffer */
	struct dmaref dma[NOUT];
};
static struct outset sets[MAXSETS];

struct fbrec {
	uint32_t id;                   /* 0: free */
	dev_t dev;                     /* framebuffer ids belong to a device, not to a descriptor */
	int owner;                     /* the descriptor it was added on */
	uint32_t w, h, pitch;
	int why;                       /* OK, or why it cannot be turned */
	struct dmaref dma;
};
static struct fbrec fbs[MAXFB];
static unsigned fb_evict;
struct crtcmark {
	uint32_t id;                   /* 0: free */
	dev_t dev;
	int owner;                     /* the descriptor that set the mode */
};
static struct crtcmark turned_crtc[MAXCRTC];

static int tables_ready;
static void init_tables(void)
{
	if (tables_ready)
		return;
	for (int i = 0; i < MAXSETS; i++) {
		sets[i].fd = -1;
		for (int j = 0; j < NOUT; j++)
			dma_none(&sets[i].dma[j]);
	}
	for (int i = 0; i < MAXFB; i++)
		dma_none(&fbs[i].dma);
	tables_ready = 1;
}

static void atfork_child(void)
{
	pthread_mutex_t fresh = PTHREAD_MUTEX_INITIALIZER;
	memcpy(&lock, &fresh, sizeof(lock));
	memcpy(&decide_lock, &fresh, sizeof(decide_lock));
	memcpy(&rga_lock, &fresh, sizeof(rga_lock));
	memcpy(&gl_lock, &fresh, sizeof(gl_lock));
}

static struct outset *find_set(int fd)
{
	for (int i = 0; i < MAXSETS; i++)
		if (sets[i].fd == fd)
			return &sets[i];
	return NULL;
}

/* Let go of a set. With kernel set, also free its framebuffers and buffers at the kernel; not
 * when its descriptor is gone or was reused, where those ids may belong to somebody else now. */
static void free_set(struct outset *s, int kernel)
{
	for (int i = 0; i < NOUT; i++) {
		dma_close(&s->dma[i]);
		if (kernel && s->fb[i])
			real_call(s->fd, DRM_IOCTL_MODE_RMFB, &s->fb[i]);
		if (kernel && s->handle[i]) {
			struct drm_mode_destroy_dumb dd = { .handle = s->handle[i] };
			real_call(s->fd, DRM_IOCTL_MODE_DESTROY_DUMB, &dd);
		}
	}
	memset(s->fb, 0, sizeof(s->fb));
	memset(s->handle, 0, sizeof(s->handle));
	memset(s->prog, 0, sizeof(s->prog));
	s->fd = -1;
	s->bad = 0;
	s->next = 0;
}

static void drop_fb(struct fbrec *f)
{
	dma_close(&f->dma);
	memset(f, 0, sizeof(*f));
	dma_none(&f->dma);
}

static void purge_owner(int fd)
{
	for (int i = 0; i < MAXFB; i++)
		if (fbs[i].id && fbs[i].owner == fd)
			drop_fb(&fbs[i]);
	for (int i = 0; i < MAXCRTC; i++)
		if (turned_crtc[i].id && turned_crtc[i].owner == fd)
			memset(&turned_crtc[i], 0, sizeof(turned_crtc[i]));
}

/* Forget what belonged to descriptors that were closed (called with the lock held). */
static void prune_closed(void)
{
	for (int i = 0; i < MAXSETS; i++)
		if (sets[i].fd >= 0 && fcntl(sets[i].fd, F_GETFD) < 0) {
			int fd = sets[i].fd;
			free_set(&sets[i], 0);
			purge_owner(fd);
		}
	for (int i = 0; i < MAXFB; i++)
		if (fbs[i].id && fcntl(fbs[i].owner, F_GETFD) < 0)
			drop_fb(&fbs[i]);
}

/* A descriptor number closed and opened again for the same device looks the same from here. Its
 * old framebuffers were freed by the kernel; ours are gone, or the number now belongs to a
 * program's own framebuffer of a different size. Then everything we kept for it is stale.
 * Called with the lock held, before the program's next framebuffer is added or a mode is set. */
static void validate_fd(int fd)
{
	struct outset *s = find_set(fd);
	if (!s)
		return;
	struct drm_mode_fb_cmd q = { .fb_id = s->fb[0] };
	int gone = real_call(fd, DRM_IOCTL_MODE_GETFB, &q) < 0 ? errno == ENOENT : (q.width != pw || q.height != ph);
	if (gone) {
		say("fd %d is a new descriptor: old buffers and framebuffers dropped", fd);
		free_set(s, 0);
		purge_owner(fd);
	}
}

/* Called with the lock held: the set for this descriptor, made when first needed. */
static struct outset *get_set(int fd)
{
	struct outset *s = find_set(fd), *free_slot = NULL;
	if (s) {
		if (s->bad > 0) {
			s->bad--;
			return NULL;
		}
		if (s->bad == 0)
			return s;
		s->bad = 0;          /* countdown over: try again below */
		free_set(s, 0);
		free_slot = s;
	} else {
		prune_closed();
		for (int i = 0; i < MAXSETS && !free_slot; i++)
			if (sets[i].fd < 0)
				free_slot = &sets[i];
	}
	if (!free_slot) {
		say("no room for another descriptor's buffers");
		return NULL;
	}
	s = free_slot;
	s->fd = fd;
	for (int i = 0; i < NOUT; i++) {
		struct drm_mode_create_dumb cd = { .width = pw, .height = ph, .bpp = 32 };
		if (real_call(fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) < 0) {
			say("create_dumb failed (errno %d)", errno);
			goto fail;
		}
		s->handle[i] = cd.handle;
		if (cd.pitch != pw * 4) {
			say("our buffer's pitch %u is not %u", cd.pitch, pw * 4);
			goto fail;
		}
		struct drm_mode_fb_cmd2 f = { .width = cd.width, .height = cd.height, .pixel_format = DRM_FORMAT_XRGB8888 };
		f.handles[0] = cd.handle; f.pitches[0] = cd.pitch;
		if (real_call(fd, DRM_IOCTL_MODE_ADDFB2, &f) < 0) {
			say("addfb2 failed (errno %d)", errno);
			goto fail;
		}
		s->fb[i] = f.fb_id;
		if (dma_export(fd, cd.handle, &s->dma[i]) < 0) {
			say("prime export of our buffer failed (errno %d)", errno);
			goto fail;
		}
		say("fd %d: buffer %d is fb %u %ux%u pitch %u", fd, i, f.fb_id, cd.width, cd.height, cd.pitch);
	}
	return s;
fail:
	free_set(s, 1);
	s->fd = fd;
	s->bad = 300;
	return NULL;
}

/* ---- Framebuffers ----------------------------------------------------------------------------- */

static struct fbrec *find_fb(dev_t dev, uint32_t id)
{
	if (!id)
		return NULL;
	for (int i = 0; i < MAXFB; i++)
		if (fbs[i].id == id && fbs[i].dev == dev)
			return &fbs[i];
	return NULL;
}

/* Called with the lock held. Only framebuffers of exactly the shown size are tracked. */
static void add_fb(dev_t dev, int fd, uint32_t id, uint32_t w, uint32_t h, uint32_t pitch, uint32_t handle,
		   uint32_t fourcc, int modifier, uint32_t offset)
{
	struct fbrec *slot = find_fb(dev, id);
	if (slot)                      /* the id is being reused: whatever it was, it is not that now */
		drop_fb(slot);
	if (!id || w != ph || h != pw)
		return;
	prune_closed();
	for (int i = 0; i < MAXFB && !slot; i++)
		if (!fbs[i].id)
			slot = &fbs[i];
	if (!slot) {
		slot = &fbs[fb_evict++ % MAXFB];
		say("framebuffer table full: forgetting fb %u", slot->id);
		drop_fb(slot);
	}
	*slot = (struct fbrec){ .id = id, .dev = dev, .owner = fd, .w = w, .h = h, .pitch = pitch };
	dma_none(&slot->dma);
	if (fourcc != DRM_FORMAT_XRGB8888 && fourcc != DRM_FORMAT_ARGB8888)
		slot->why = C_FORMAT;
	else if (modifier)
		slot->why = C_MODIFIER;
	else if (offset || !handle)
		slot->why = C_OFFSET;
	else if (dma_export(fd, handle, &slot->dma) < 0)
		slot->why = C_EXPORT;
	if (slot->why)
		say("fb %u %ux%u: %s", id, w, h, cause_text[slot->why]);
	else
		say("fb %u %ux%u pitch %u %.4s", id, w, h, pitch, (char *)&fourcc);
}

/* ---- Waiting for the GPU ---------------------------------------------------------------------- */

/* The Mali driver puts no fences on its buffers: wait for the program's frame to be drawn. The
 * libraries found are kept open so the pointers cannot go stale under us. */
static void *gl_cur, *gl_fin;

static void gl_resolve(void)
{
	static const char *const libs[] = { "libEGL.so.1", "libEGL.so", "libGLESv2.so.2", "libGLESv2.so",
					    "libGLESv1_CM.so.1", "libmali.so.1", "libmali.so", NULL };
	static void *handles[8];
	static unsigned tries;
	pthread_mutex_lock(&gl_lock);
	if ((!gl_cur || !gl_fin) && (tries < 8 || tries % 120 == 0)) {
		void *cur = dlsym(RTLD_DEFAULT, "eglGetCurrentContext");
		void *fin = dlsym(RTLD_DEFAULT, "glFinish");
		/* A program may have loaded GL privately (SDL does, with dlopen): ask the loaded copy itself. */
		for (int i = 0; libs[i] && (!cur || !fin); i++) {
			if (!handles[i])
				handles[i] = dlopen(libs[i], RTLD_NOLOAD | RTLD_LAZY);
			if (handles[i]) {
				if (!cur)
					cur = dlsym(handles[i], "eglGetCurrentContext");
				if (!fin)
					fin = dlsym(handles[i], "glFinish");
			}
		}
		if (cur && fin) {
			__atomic_store_n(&gl_cur, cur, __ATOMIC_RELEASE);
			__atomic_store_n(&gl_fin, fin, __ATOMIC_RELEASE);
			say("gl sync found");
		} else if (tries == 7) {
			say("gl sync not found (frames may be copied early)");
		}
	}
	tries++;
	pthread_mutex_unlock(&gl_lock);
}

/* Called without the lock held. */
static void wait_gpu(void)
{
	void *cur = __atomic_load_n(&gl_cur, __ATOMIC_ACQUIRE), *fin = __atomic_load_n(&gl_fin, __ATOMIC_ACQUIRE);
	if (!cur || !fin) {
		gl_resolve();
		cur = __atomic_load_n(&gl_cur, __ATOMIC_ACQUIRE);
		fin = __atomic_load_n(&gl_fin, __ATOMIC_ACQUIRE);
	}
	if (cur && fin && ((void *(*)(void))cur)())
		((void (*)(void))fin)();
}

/* ---- The turn --------------------------------------------------------------------------------- */

static double t_sum, t_max;
static unsigned t_n;

/* Is this one of the panel's own portrait framebuffers (a program restoring the screen it found)?
 * Such a frame needs no turn and goes through as it is. */
static int native_fb(int fd, uint32_t id)
{
	struct drm_mode_fb_cmd q = { .fb_id = id };
	return real_call(fd, DRM_IOCTL_MODE_GETFB, &q) == 0 && q.width == pw && q.height == ph;
}

/* Called with the lock held. Turn the program's frame into our next buffer. Returns that
 * buffer's fb id, or 0 with the cause logged; *idx says which buffer, for commit_turn. */
static uint32_t turn(int fd, struct fbrec *f, unsigned *idx)
{
	if (!f) {
		fail_once(C_UNKNOWN);
		return 0;
	}
	if (f->why) {
		fail_once(f->why);
		return 0;
	}
	if (!dma_ok(&f->dma)) {
		fail_once(C_STALE);
		drop_fb(f);
		return 0;
	}
	struct outset *s = get_set(fd);
	if (!s) {
		fail_once(C_BUFFERS);
		return 0;
	}
	double t0 = now_ms();
	if (!dma_ok(&s->dma[s->next]) || rga_turn(f->dma.fd, f->w, f->h, f->pitch, s->dma[s->next].fd) < 0) {
		fail_once(C_BLIT);
		return 0;
	}
	double t1 = now_ms();
	if (stats_on) {
		t_sum += t1 - t0;
		if (t1 - t0 > t_max)
			t_max = t1 - t0;
		if (++t_n == STATS_EVERY) {
			say("turn %.2f ms average, %.2f ms worst over %d frames", t_sum / t_n, t_max, STATS_EVERY);
			t_sum = t_max = 0;
			t_n = 0;
		}
	}
	*idx = s->next;
	return s->fb[*idx];
}

/* The kernel took the frame: the buffer is in use, and this is the program's fb behind it. */
static void commit_turn(int fd, unsigned idx, uint32_t prog_fb)
{
	struct outset *s = find_set(fd);
	if (s) {
		s->prog[idx] = prog_fb;
		s->next = (idx + 1) % NOUT;
	}
}

static int crtc_is_turned(dev_t dev, uint32_t id)
{
	for (int i = 0; i < MAXCRTC; i++)
		if (turned_crtc[i].id == id && turned_crtc[i].dev == dev)
			return 1;
	return 0;
}

static void crtc_mark(dev_t dev, int fd, uint32_t id, int on)
{
	int free_i = -1;
	for (int i = 0; i < MAXCRTC; i++) {
		if (turned_crtc[i].id == id && turned_crtc[i].dev == dev) {
			if (!on)
				memset(&turned_crtc[i], 0, sizeof(turned_crtc[i]));
			else
				turned_crtc[i].owner = fd;
			return;
		}
		if (!turned_crtc[i].id && free_i < 0)
			free_i = i;
	}
	if (on && free_i >= 0)
		turned_crtc[free_i] = (struct crtcmark){ .id = id, .dev = dev, .owner = fd };
}

/* Before the swap is committed: one real turn, through the same path frames will take. Called
 * with the lock held. */
static int self_test(int fd)
{
	struct outset *s = get_set(fd);
	if (!s) {
		say("self-test: no output buffers");
		return 0;
	}
	struct drm_mode_create_dumb cd = { .width = ph, .height = pw, .bpp = 32 };
	struct dmaref src;
	int ok = 0;
	dma_none(&src);
	if (real_call(fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) < 0) {
		say("self-test: no scratch buffer (errno %d)", errno);
		goto out;
	}
	if (cd.pitch != ph * 4)
		say("self-test: scratch pitch %u is not %u", cd.pitch, ph * 4);
	else if (dma_export(fd, cd.handle, &src) < 0)
		say("self-test: scratch export failed (errno %d)", errno);
	else if (rga_turn(src.fd, ph, pw, cd.pitch, s->dma[0].fd) < 0)
		say("self-test: the RGA turn failed");
	else
		ok = 1;
	dma_close(&src);
	{
		struct drm_mode_destroy_dumb dd = { .handle = cd.handle };
		real_call(fd, DRM_IOCTL_MODE_DESTROY_DUMB, &dd);
	}
out:
	if (!ok)
		free_set(s, 1);
	return ok;
}

/* ---- Deciding --------------------------------------------------------------------------------- */

static int turn_state;   /* 0 not decided, 1 turning, -1 inert for the life of the process */

/* Called without the lock held, with a primary DRM descriptor: is the picture turned in this
 * process? The first caller finds the panel, loads librga and runs the self-test. */
static int decide(int fd)
{
	int st = __atomic_load_n(&turn_state, __ATOMIC_ACQUIRE);
	if (st)
		return st > 0;
	pthread_mutex_lock(&decide_lock);
	st = turn_state;
	if (!st) {
		int ok = 0;
		if (!probe_panel(fd)) {
			say("no portrait DSI panel: nothing is turned");
		} else if (rga_load()) {
			pthread_mutex_lock(&lock);
			init_tables();
			ok = self_test(fd);
			pthread_mutex_unlock(&lock);
			if (ok)
				say("self-test passed, turning %s", rot_cw ? "clockwise" : "counter-clockwise");
			else
				say("self-test failed: nothing is turned");
		}
		st = ok ? 1 : -1;
		__atomic_store_n(&turn_state, st, __ATOMIC_RELEASE);
	}
	pthread_mutex_unlock(&decide_lock);
	return st > 0;
}

/* ---- Translations that need no lock and no table ---------------------------------------------- */

/* Only what is fixed once the start-up decision is made (panel_mode, shown_mode, pw, ph, panel_conn,
 * disabled) is read here, so the nested path of ioctl() can use these too. */

/* GETCONNECTOR came back: show the panel's mode swapped. asked is the mode count the program gave. */
static void show_connector(struct drm_mode_get_connector *a, uint32_t asked)
{
	if (a->connector_id != panel_conn)
		return;
	if (a->modes_ptr && asked) {
		struct drm_mode_modeinfo *m = (void *)(uintptr_t)a->modes_ptr;
		uint32_t n = a->count_modes < asked ? a->count_modes : asked;
		for (uint32_t i = 0; i < n; i++)
			if (same_timing(&m[i], &panel_mode))
				swap_mode(&m[i]);
	}
	uint32_t t = a->mm_width;
	a->mm_width = a->mm_height;
	a->mm_height = t;
}

static void show_crtc_mode(struct drm_mode_crtc *a)
{
	if (a->mode_valid && same_timing(&a->mode, &panel_mode))
		swap_mode(&a->mode);
}

/* Is this SETCRTC asking for the shown (landscape) mode? Exact timing, or, on the panel's own
 * connector, any mode of the shown size: a program that adjusted the clock or flags of the mode it
 * was shown still means the panel's mode, and landscape timings must never reach the panel. */
static int wants_shown_mode(const struct drm_mode_crtc *a)
{
	if (!a->mode_valid)
		return 0;
	if (same_timing(&a->mode, &shown_mode))
		return 1;
	if (a->mode.hdisplay != ph || a->mode.vdisplay != pw || a->count_connectors != 1 || !a->set_connectors_ptr)
		return 0;
	return *(const uint32_t *)(uintptr_t)a->set_connectors_ptr == panel_conn;
}

/* A call made from a signal handler while this thread is inside the library. No lock, no table, no
 * shared state is touched. Once the start-up decision is made, the mode translations still apply
 * (a handler that puts the screen back sets the mode it got from GETCRTC). */
static int nested_call(int fd, unsigned long req, void *arg)
{
	dev_t dev;
	int r;

	if (__atomic_load_n(&cfg_ready, __ATOMIC_ACQUIRE) != 1 || disabled ||
	    __atomic_load_n(&turn_state, __ATOMIC_ACQUIRE) <= 0 || !drm_node(fd, &dev))
		return real_call(fd, req, arg);
	switch (req) {
	case DRM_IOCTL_MODE_GETCONNECTOR: {
		struct drm_mode_get_connector *a = arg;
		uint32_t asked = a->count_modes;
		r = real_call(fd, req, arg);
		if (r == 0)
			show_connector(a, asked);
		return r;
	}
	case DRM_IOCTL_MODE_GETCRTC:
		r = real_call(fd, req, arg);
		if (r == 0)
			show_crtc_mode(arg);
		return r;
	case DRM_IOCTL_MODE_SETCRTC: {
		struct drm_mode_crtc a = *(struct drm_mode_crtc *)arg;
		if (!wants_shown_mode(&a))
			return real_call(fd, req, arg);
		a.mode = panel_mode;
		return real_call(fd, req, &a);
	}
	default:
		return real_call(fd, req, arg);
	}
}

/* ---- The wrapper ------------------------------------------------------------------------------ */

static int handle(int fd, unsigned long req, void *arg)
{
	dev_t dev;
	int r;

	switch (req) {
	case DRM_IOCTL_SET_CLIENT_CAP:
	case DRM_IOCTL_MODE_GETCONNECTOR:
	case DRM_IOCTL_MODE_GETCRTC:
	case DRM_IOCTL_MODE_ADDFB:
	case DRM_IOCTL_MODE_ADDFB2:
	case DRM_IOCTL_MODE_RMFB:
	case DRM_IOCTL_MODE_SETCRTC:
	case DRM_IOCTL_MODE_PAGE_FLIP:
		break;
	default:
		return real_call(fd, req, arg);
	}
	settings();
	if (disabled || !drm_node(fd, &dev))
		return real_call(fd, req, arg);
	if (req == DRM_IOCTL_SET_CLIENT_CAP) {   /* the legacy API only */
		struct drm_set_client_cap *a = arg;
		if (a->capability != DRM_CLIENT_CAP_ATOMIC || !a->value || !decide(fd))
			return real_call(fd, req, arg);
		say("atomic refused");
		errno = EOPNOTSUPP;
		return -1;
	}
	if (!decide(fd))
		return real_call(fd, req, arg);

	switch (req) {
	case DRM_IOCTL_MODE_GETCONNECTOR: {   /* show the panel's mode swapped */
		struct drm_mode_get_connector *a = arg;
		uint32_t asked = a->count_modes;
		r = real_call(fd, req, arg);
		if (r == 0)
			show_connector(a, asked);
		return r;
	}
	case DRM_IOCTL_MODE_GETCRTC: {   /* report the program's mode and framebuffer, not ours */
		struct drm_mode_crtc *a = arg;
		r = real_call(fd, req, arg);
		if (r != 0)
			return r;
		show_crtc_mode(a);
		pthread_mutex_lock(&lock);
		struct outset *s = find_set(fd);
		for (int i = 0; s && a->fb_id && i < NOUT; i++)
			if (s->fb[i] == a->fb_id && s->prog[i])
				a->fb_id = s->prog[i];
		pthread_mutex_unlock(&lock);
		return 0;
	}
	case DRM_IOCTL_MODE_ADDFB: {
		struct drm_mode_fb_cmd *a = arg;
		pthread_mutex_lock(&lock);
		validate_fd(fd);
		pthread_mutex_unlock(&lock);
		r = real_call(fd, req, arg);
		if (r == 0) {
			pthread_mutex_lock(&lock);
			add_fb(dev, fd, a->fb_id, a->width, a->height, a->pitch, a->handle,
			       a->bpp == 32 ? DRM_FORMAT_XRGB8888 : 0, 0, 0);
			pthread_mutex_unlock(&lock);
		}
		return r;
	}
	case DRM_IOCTL_MODE_ADDFB2: {
		struct drm_mode_fb_cmd2 *a = arg;
		pthread_mutex_lock(&lock);
		validate_fd(fd);
		pthread_mutex_unlock(&lock);
		r = real_call(fd, req, arg);
		if (r == 0) {
			int modifier = (a->flags & DRM_MODE_FB_MODIFIERS) && a->modifier[0];
			pthread_mutex_lock(&lock);
			add_fb(dev, fd, a->fb_id, a->width, a->height, a->pitches[0], a->handles[0], a->pixel_format,
			       modifier, a->offsets[0]);
			pthread_mutex_unlock(&lock);
		}
		return r;
	}
	case DRM_IOCTL_MODE_RMFB: {
		uint32_t id = *(uint32_t *)arg;
		pthread_mutex_lock(&lock);
		struct fbrec *f = find_fb(dev, id);
		if (f)
			drop_fb(f);
		pthread_mutex_unlock(&lock);
		return real_call(fd, req, arg);
	}
	case DRM_IOCTL_MODE_SETCRTC: {
		struct drm_mode_crtc a = *(struct drm_mode_crtc *)arg;
		int shown = wants_shown_mode(&a);
		pthread_mutex_lock(&lock);
		/* Without a mode: a landscape framebuffer of ours is turned even if this process never
		 * set the mode (it took over a running CRTC). */
		int want = shown || (!a.mode_valid && a.fb_id &&
				     (crtc_is_turned(dev, a.crtc_id) || find_fb(dev, a.fb_id)));
		if (!want && (a.mode_valid || !a.fb_id))
			crtc_mark(dev, fd, a.crtc_id, 0);
		pthread_mutex_unlock(&lock);
		if (!want)
			return real_call(fd, req, arg);
		if (shown)
			a.mode = panel_mode;
		if (!a.fb_id)
			return real_call(fd, req, &a);   /* switching the CRTC off */
		wait_gpu();
		pthread_mutex_lock(&lock);
		validate_fd(fd);
		unsigned idx = 0;
		struct fbrec *f = find_fb(dev, a.fb_id);
		if (!f && native_fb(fd, a.fb_id)) {
			crtc_mark(dev, fd, a.crtc_id, 0);
			pthread_mutex_unlock(&lock);
			return real_call(fd, req, &a);
		}
		uint32_t fb = turn(fd, f, &idx);
		if (!fb) {
			pthread_mutex_unlock(&lock);
			errno = EINVAL;
			return -1;
		}
		uint32_t prog = a.fb_id;
		a.fb_id = fb;
		a.x = a.y = 0;
		r = real_call(fd, req, &a);
		if (r == 0) {
			commit_turn(fd, idx, prog);
			crtc_mark(dev, fd, a.crtc_id, 1);
			say("setcrtc fb %u -> %u", prog, fb);
		}
		pthread_mutex_unlock(&lock);
		return r;
	}
	case DRM_IOCTL_MODE_PAGE_FLIP: {
		struct drm_mode_crtc_page_flip a = *(struct drm_mode_crtc_page_flip *)arg;
		pthread_mutex_lock(&lock);
		/* A tracked landscape framebuffer needs the turn, whoever set the mode. */
		int want = find_fb(dev, a.fb_id) != NULL;
		pthread_mutex_unlock(&lock);
		if (!want)
			return real_call(fd, req, arg);
		wait_gpu();
		pthread_mutex_lock(&lock);
		unsigned idx = 0;
		struct fbrec *f = find_fb(dev, a.fb_id);
		if (!f && native_fb(fd, a.fb_id)) {
			pthread_mutex_unlock(&lock);
			return real_call(fd, req, arg);
		}
		uint32_t fb = turn(fd, f, &idx);
		if (!fb) {
			pthread_mutex_unlock(&lock);
			errno = EINVAL;
			return -1;
		}
		uint32_t prog = a.fb_id;
		a.fb_id = fb;
		r = real_call(fd, req, &a);
		if (r == 0) {
			commit_turn(fd, idx, prog);
		} else if (errno == ENOENT) {   /* our buffers are gone (a new descriptor on an old number) */
			int e = errno;
			struct outset *s = find_set(fd);
			say("flip: our fb %u is gone, buffers dropped", fb);
			if (s)
				free_set(s, 0);
			errno = e;
		}
		pthread_mutex_unlock(&lock);
		return r;
	}
	default:
		return real_call(fd, req, arg);
	}
}

int ioctl(int fd, unsigned long req, ...)
{
	va_list ap;
	va_start(ap, req);
	void *arg = va_arg(ap, void *);
	va_end(ap);

	real_resolve();
	if (_IOC_TYPE(req) != 'd' || !arg)
		return real_call(fd, req, arg);
	/* A call made from a signal handler while this thread is inside the library: no lock, no table. */
	if (in_wrapper)
		return nested_call(fd, req, arg);
	in_wrapper = 1;
	/* A cancelled thread must not be left holding a lock inside a close() or a log write. */
	int old_cancel;
	pthread_setcancelstate(PTHREAD_CANCEL_DISABLE, &old_cancel);
	int r = handle(fd, req, arg);
	pthread_setcancelstate(old_cancel, &old_cancel);
	in_wrapper = 0;
	return r;
}
