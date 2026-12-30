// SPDX-License-Identifier: GPL-2.0
/*
 * basedos_panel: change the 350H Ultra panel's refresh rate in place, through sysfs.
 *
 * Rewrites the vertical total of the RK3576 VOP2 video port 0 (and the matching DSI2 front
 * porch) while the frontend keeps the display, then lets a modeset by the display driver put
 * the timing back by itself. Interface: /sys/kernel/baseos_panel/, BaseOS's panel refresh ABI
 * (same folder, nodes and millihertz values), so its clients run unchanged. revert_ms is a
 * one-shot timer, as in BaseOS. Registers and the method are documented in docs/panel-refresh.md.
 *
 * Also keeps the backlight dark on wake until something turns it on (backlight_resume_early).
 */
#define pr_fmt(fmt) "basedos_panel: " fmt

#include <linux/backlight.h>
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>
#include <linux/mutex.h>
#include <linux/delay.h>
#include <linux/io.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/clk.h>
#include <linux/workqueue.h>
#include <linux/suspend.h>
#include <linux/notifier.h>
#include <linux/math64.h>
#include <linux/preempt.h>

/* VOP2 */
#define VOP_REG_CFG_DONE	0x000
#define VOP_SYS_STATUS0		0x060
#define VOP_VP0_DSP_CTRL	0xc00
#define VOP_VP0_HTOTAL_HS_END	0xc48
#define VOP_VP0_VTOTAL_VS_END	0xc50
#define VOP_VP0_VACT_ST_END	0xc54
#define VP_STANDBY		BIT(31)
#define VTOTAL_IMD		BIT(15)
/* Commit video port 0 at the next frame; without bit 15 only "immediate" fields take effect. */
#define CFG_DONE_VP0		(BIT(16) | BIT(15) | BIT(0))
/* DSI2 */
#define DSI_IPI_VID_HLINE_MAN_CFG	0x31c
#define DSI_IPI_VID_VFP_MAN_CFG	0x33c

#define SAFE_MIN_MHZ		48000
#define VTOTAL_MAX		8191
#define VFP_MAX			8191
#define LINE_MARGIN		100
#define LINE_WAIT_MS		60

/* Folder under /sys/kernel: BaseOS's ABI name. Follows BaseOS if it renames the folder. */
#define SYSFS_DIR		"baseos_panel"

static void __iomem *vop, *dsi;
static struct clk *dclk;
static struct device *vop_dev, *dsi_dev;
static struct kobject *kobj;

static DEFINE_MUTEX(lock);
static bool stock_valid;
static u32 stock_vtotal, stock_vs_reg, stock_vfp;
static u32 last_written;	/* vtotal this module last wrote, 0 = none (panel at stock) */
static bool allow_unsafe;
static unsigned int revert_ms;
static struct delayed_work revert_work;
static struct notifier_block pm_nb;

/*
 * Registers of a power-gated block can hang the bus when read: touch them only while both the
 * VOP and the DSI host are runtime-active (and stay so until hw_put()). Never wakes anything.
 */
static int hw_get(void)
{
	if (pm_runtime_get_if_in_use(vop_dev) <= 0)
		return -EBUSY;
	if (pm_runtime_get_if_in_use(dsi_dev) <= 0) {
		pm_runtime_put(vop_dev);
		return -EBUSY;
	}
	return 0;
}

static void hw_put(void)
{
	pm_runtime_put(dsi_dev);
	pm_runtime_put(vop_dev);
}

static inline u32 vrd(u32 off) { return readl(vop + off); }
static inline void vwr(u32 off, u32 v) { writel(v, vop + off); }

static u32 live_vtotal(void) { return (vrd(VOP_VP0_VTOTAL_VS_END) >> 16) & 0x1fff; }
static u32 live_htotal(void) { return (vrd(VOP_VP0_HTOTAL_HS_END) >> 16) & 0x1fff; }

static u32 rate_mhz(unsigned long pclk, u32 ht, u32 vt)
{
	return DIV64_U64_ROUND_CLOSEST((u64)pclk * 1000, (u64)ht * vt);
}

/* The port is running: not in standby and a non-zero vtotal. Under lock. */
static int port_active(void)
{
	if (vrd(VOP_VP0_DSP_CTRL) & VP_STANDBY || !live_vtotal())
		return -EBUSY;
	return 0;
}

static void capture_stock(void)
{
	stock_vtotal = live_vtotal();
	stock_vs_reg = vrd(VOP_VP0_VTOTAL_VS_END) & ~VTOTAL_IMD;
	stock_vfp = readl(dsi + DSI_IPI_VID_VFP_MAN_CFG) & 0x1fff;
	stock_valid = true;
	last_written = 0;
}

/*
 * Bring our idea of the panel's state in line with the registers, and capture stock when it is
 * first needed. A vtotal that is neither what we wrote nor stock means the display driver did a
 * modeset (it rewrites the timing from the mode): that is the new stock. Under lock.
 */
static int sync_state(void)
{
	u32 vt;
	int ret = port_active();

	if (ret)
		return ret;
	vt = live_vtotal();
	if (!stock_valid) {
		capture_stock();
	} else if (last_written) {
		if (vt == stock_vtotal)
			last_written = 0;
		else if (vt != last_written)
			capture_stock();
	} else if (vt != stock_vtotal) {
		capture_stock();
	}
	return 0;
}

static int pclk_get(unsigned long *pclk)
{
	*pclk = clk_get_rate(dclk);
	return *pclk ? 0 : -EBUSY;
}

/* Wait for a scan line inside the active area, then run one VTOTAL write. Under lock. */
static int write_vtotal(u32 reg)
{
	unsigned long end = jiffies + msecs_to_jiffies(LINE_WAIT_MS) + 1;

	for (;;) {
		u32 act = vrd(VOP_VP0_VACT_ST_END);
		u32 st = (act >> 16) & 0x1fff, en = act & 0x1fff;
		u32 line;

		preempt_disable();
		line = (vrd(VOP_SYS_STATUS0) >> 16) & 0x1fff;
		if (line >= st && line + LINE_MARGIN < en) {
			vwr(VOP_VP0_VTOTAL_VS_END, reg);
			vwr(VOP_REG_CFG_DONE, 0x00010001);
			preempt_enable();
			return 0;
		}
		preempt_enable();
		if (time_after(jiffies, end))
			return -EBUSY;
		usleep_range(200, 500);
	}
}

static void set_vfp(u32 vfp)
{
	writel(vfp & 0x1fff, dsi + DSI_IPI_VID_VFP_MAN_CFG);
}

/* The line length and vsync widths of the panel's mode in the device tree, 0 if it isn't there. */
static int dt_timing(struct device_node *dsi_np, u32 *ht, u32 *hsync, u32 *vt, u32 *vsync)
{
	static const char * const names[] = {
		"hactive", "hfront-porch", "hsync-len", "hback-porch",
		"vactive", "vfront-porch", "vsync-len", "vback-porch",
	};
	struct device_node *panel, *timings, *t;
	u32 v[ARRAY_SIZE(names)];
	int i, ret = -ENOENT;

	panel = of_get_child_by_name(dsi_np, "panel");
	timings = of_get_child_by_name(panel, "display-timings");
	t = timings ? of_get_next_child(timings, NULL) : NULL;
	if (t) {
		for (i = 0, ret = 0; i < ARRAY_SIZE(names) && !ret; i++)
			ret = of_property_read_u32(t, names[i], &v[i]);
	}
	of_node_put(t);
	of_node_put(timings);
	of_node_put(panel);
	if (ret)
		return ret;
	*ht = v[0] + v[1] + v[2] + v[3];
	*hsync = v[2];
	*vt = v[4] + v[5] + v[6] + v[7];
	*vsync = v[6];
	return 0;
}

/*
 * The kernel can take the panel over from U-Boot as it is, U-Boot's logo still showing
 * (initrd/boot.cmd). It then believes the panel runs the device tree's 60 Hz mode, but U-Boot
 * set GKD's, with a longer line. Shorten the line in place, so the two agree. Does nothing when
 * the driver set the mode itself, or when more than the line length differs. Under lock, with
 * the hardware held.
 */
static void match_boot_timing(struct device_node *dsi_np)
{
	u32 ht, hsync, vt, vsync, hreg, vreg, old, hline;
	int i;

	if (port_active() || dt_timing(dsi_np, &ht, &hsync, &vt, &vsync))
		return;
	hreg = vrd(VOP_VP0_HTOTAL_HS_END);
	vreg = vrd(VOP_VP0_VTOTAL_VS_END);
	old = live_htotal();
	if (!old || old == ht)
		return;
	if ((hreg & 0x1fff) != hsync || live_vtotal() != vt || (vreg & 0x1fff) != vsync) {
		pr_info("boot timing %08x %08x isn't the panel's mode, left alone\n", hreg, vreg);
		return;
	}
	hline = readl(dsi + DSI_IPI_VID_HLINE_MAN_CFG);
	vwr(VOP_VP0_HTOTAL_HS_END, ht << 16 | hsync);
	vwr(VOP_REG_CFG_DONE, CFG_DONE_VP0);
	/* It reads back once a new frame has taken it; the DSI host's line follows in that blank. */
	for (i = 0; i < 400 && live_htotal() != ht; i++)
		usleep_range(80, 120);
	if (live_htotal() != ht) {
		vwr(VOP_VP0_HTOTAL_HS_END, hreg);
		pr_warn("boot timing: line length %u -> %u not taken\n", old, ht);
		return;
	}
	writel(DIV_ROUND_CLOSEST_ULL((u64)hline * ht, old), dsi + DSI_IPI_VID_HLINE_MAN_CFG);
	pr_info("boot timing: line length %u -> %u\n", old, ht);
}

/* Put stock back. Under lock; stock_valid. */
static int restore_stock_locked(void)
{
	int ret;

	if (!last_written)
		return 0;
	if (hw_get()) {
		/* Powered down: a modeset will rewrite everything. */
		last_written = 0;
		return 0;
	}
	if (port_active()) {
		last_written = 0;
		hw_put();
		return 0;
	}
	ret = write_vtotal(stock_vs_reg | VTOTAL_IMD);
	if (ret) {
		hw_put();
		return ret;
	}
	msleep(25);	/* one frame, then drop the immediate bit again */
	vwr(VOP_VP0_VTOTAL_VS_END, stock_vs_reg);
	vwr(VOP_REG_CFG_DONE, 0x00010001);
	set_vfp(stock_vfp);
	last_written = 0;
	hw_put();
	return 0;
}

/* Stock back from any state, without a sysfs caller. Under lock. */
static void restore_stock_any_locked(void)
{
	if (stock_valid && last_written) {
		if (hw_get()) {
			last_written = 0;
		} else {
			if (sync_state() == 0 && last_written)
				restore_stock_locked();
			hw_put();
		}
	}
}

/* Stock back and the revert timer disarmed: sleep and unload. Not under lock. */
static void restore_stock_nolock_cancel(void)
{
	mutex_lock(&lock);
	revert_ms = 0;
	cancel_delayed_work(&revert_work);
	restore_stock_any_locked();
	mutex_unlock(&lock);
}

/* One shot: revert_ms goes back to 0 when it fires. */
static void revert_fn(struct work_struct *w)
{
	mutex_lock(&lock);
	if (revert_ms) {
		pr_info("revert_ms elapsed, restoring stock refresh rate\n");
		revert_ms = 0;
		restore_stock_any_locked();
	}
	mutex_unlock(&lock);
}

/* Values that depend on the live state; under lock, after sync_state() succeeded. */
static u32 vtotal_for_safe_max(void) { return stock_vtotal - stock_vfp + 1; }

static void limits(unsigned long pclk, u32 ht, u32 *mn, u32 *mx)
{
	*mx = rate_mhz(pclk, ht, vtotal_for_safe_max());
	*mn = allow_unsafe ? rate_mhz(pclk, ht, VTOTAL_MAX) : SAFE_MIN_MHZ;
}

static int set_rate(u32 mhz)
{
	unsigned long pclk;
	u32 ht, mn, mx, vt, vfp, reg;
	int ret;

	ret = sync_state();
	if (ret)
		return ret;
	ret = pclk_get(&pclk);
	if (ret)
		return ret;
	ht = live_htotal();
	if (!ht)
		return -EBUSY;
	limits(pclk, ht, &mn, &mx);
	if (mhz < mn || mhz > mx)
		return -EINVAL;
	vt = DIV64_U64_ROUND_CLOSEST((u64)pclk * 1000, (u64)ht * mhz);
	if (vt > VTOTAL_MAX)
		vt = VTOTAL_MAX;
	if (vt < vtotal_for_safe_max())
		vt = vtotal_for_safe_max();
	if (vt == stock_vtotal)
		return restore_stock_locked();
	vfp = stock_vfp + (vt - stock_vtotal);
	if (vfp > VFP_MAX)
		return -EINVAL;
	reg = (vt << 16) | (vrd(VOP_VP0_VTOTAL_VS_END) & 0x1fff) | VTOTAL_IMD;
	ret = write_vtotal(reg);
	if (ret)
		return ret;
	last_written = vt;
	set_vfp(vfp);
	return 0;
}

/* (Re)start the revert timer if one is set. Under lock. */
static void arm_revert(void)
{
	if (revert_ms)
		mod_delayed_work(system_wq, &revert_work, msecs_to_jiffies(revert_ms));
}

/* ---- sysfs ---- */

/* Stock back, from a sysfs write; disarms the revert timer. Under lock. */
static int reset_locked(void)
{
	int ret = 0;

	revert_ms = 0;
	cancel_delayed_work(&revert_work);

	if (stock_valid && last_written) {
		if (hw_get()) {
			last_written = 0;	/* powered down: a modeset restores the timing */
		} else {
			ret = sync_state();
			if (!ret)
				ret = restore_stock_locked();
			hw_put();
		}
	}
	return ret;
}

static ssize_t refresh_mhz_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	unsigned long pclk;
	u32 ht, vt;
	int ret;

	mutex_lock(&lock);
	ret = hw_get();
	if (!ret) {
		ret = port_active();
		if (!ret)
			ret = pclk_get(&pclk);
		if (!ret) {
			ht = live_htotal();
			vt = live_vtotal();
			ret = sprintf(buf, "%u\n", rate_mhz(pclk, ht, vt));
		}
		hw_put();
	}
	mutex_unlock(&lock);
	return ret;
}

static ssize_t refresh_mhz_store(struct kobject *k, struct kobj_attribute *a,
				 const char *buf, size_t n)
{
	u32 mhz;
	int ret;
	char tmp[16];

	strscpy(tmp, buf, sizeof(tmp));
	strim(tmp);
	mutex_lock(&lock);
	if (!strcmp(tmp, "0") || !strcmp(tmp, "stock") || !strcmp(tmp, "reset")) {
		ret = reset_locked();
	} else {
		ret = kstrtou32(tmp, 10, &mhz);
		if (!ret)
			ret = hw_get();
		if (!ret) {
			ret = set_rate(mhz);
			hw_put();
		}
		if (!ret)
			arm_revert();
	}
	mutex_unlock(&lock);
	return ret ? ret : n;
}

/* Read-only values: fn computes into *out under lock. */
enum { V_STOCK, V_SAFE_MIN, V_SAFE_MAX, V_MIN, V_MAX };

static ssize_t val_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	unsigned long pclk;
	u32 ht, mn, mx, v = 0;
	int ret, which;

	which = !strcmp(a->attr.name, "stock_mhz") ? V_STOCK :
		!strcmp(a->attr.name, "safe_min_mhz") ? V_SAFE_MIN :
		!strcmp(a->attr.name, "safe_max_mhz") ? V_SAFE_MAX :
		!strcmp(a->attr.name, "min_mhz") ? V_MIN : V_MAX;
	mutex_lock(&lock);
	ret = hw_get();
	if (ret)
		goto out;
	ret = sync_state();
	if (!ret)
		ret = pclk_get(&pclk);
	if (!ret) {
		ht = live_htotal();
		limits(pclk, ht, &mn, &mx);
		switch (which) {
		case V_STOCK: v = rate_mhz(pclk, ht, stock_vtotal); break;
		case V_SAFE_MIN: v = SAFE_MIN_MHZ; break;
		case V_SAFE_MAX: v = rate_mhz(pclk, ht, vtotal_for_safe_max()); break;
		case V_MIN: v = mn; break;
		default: v = mx; break;
		}
		ret = sprintf(buf, "%u\n", v);
	}
	hw_put();
out:
	mutex_unlock(&lock);
	return ret;
}

static ssize_t allow_unsafe_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sprintf(buf, "%d\n", allow_unsafe);
}

static ssize_t allow_unsafe_store(struct kobject *k, struct kobj_attribute *a,
				  const char *buf, size_t n)
{
	bool v;
	int ret = kstrtobool(buf, &v);

	if (ret)
		return ret;
	mutex_lock(&lock);
	allow_unsafe = v;
	mutex_unlock(&lock);
	return n;
}

static ssize_t revert_ms_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sprintf(buf, "%u\n", revert_ms);
}

static ssize_t revert_ms_store(struct kobject *k, struct kobj_attribute *a,
			       const char *buf, size_t n)
{
	unsigned int v;
	int ret = kstrtouint(buf, 10, &v);

	if (ret)
		return ret;
	if (v > 60000)
		return -EINVAL;
	mutex_lock(&lock);
	revert_ms = v;
	if (!v)
		cancel_delayed_work(&revert_work);
	else
		arm_revert();	/* starts now, as in BaseOS */
	mutex_unlock(&lock);
	return n;
}

static ssize_t reset_store(struct kobject *k, struct kobj_attribute *a,
			   const char *buf, size_t n)
{
	int ret;

	if (!n || buf[0] != '1')
		return -EINVAL;
	mutex_lock(&lock);
	ret = reset_locked();
	mutex_unlock(&lock);
	return ret ? ret : n;
}

static ssize_t info_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	unsigned long pclk = 0;
	u32 ht = 0, vt = 0, mn = 0, mx = 0, cur = 0, st = 0;
	int active, hw, len = 0;

	mutex_lock(&lock);
	hw = hw_get() == 0;
	active = hw && port_active() == 0;
	if (active && !sync_state()) {
		pclk = clk_get_rate(dclk);
		ht = live_htotal();
		vt = live_vtotal();
		if (pclk && ht && vt) {
			limits(pclk, ht, &mn, &mx);
			cur = rate_mhz(pclk, ht, vt);
			st = rate_mhz(pclk, ht, stock_vtotal);
		}
	}
	len += sprintf(buf + len, "ACTIVE=%d\n", active);
	len += sprintf(buf + len, "PCLK_HZ=%lu\n", pclk);
	len += sprintf(buf + len, "HTOTAL=%u\n", ht);
	len += sprintf(buf + len, "VTOTAL=%u\n", vt);
	len += sprintf(buf + len, "STOCK_VTOTAL=%u\n", stock_valid ? stock_vtotal : 0);
	len += sprintf(buf + len, "STOCK_VFP=%u\n", stock_valid ? stock_vfp : 0);
	len += sprintf(buf + len, "DSI_VFP=%u\n", hw ? readl(dsi + DSI_IPI_VID_VFP_MAN_CFG) & 0x1fff : 0);
	len += sprintf(buf + len, "VCNT=%u\n", hw ? (vrd(VOP_SYS_STATUS0) >> 16) & 0x1fff : 0);
	len += sprintf(buf + len, "REFRESH_MHZ=%u\n", cur);
	len += sprintf(buf + len, "STOCK_MHZ=%u\n", st);
	len += sprintf(buf + len, "MIN_MHZ=%u\n", mn);
	len += sprintf(buf + len, "MAX_MHZ=%u\n", mx);
	len += sprintf(buf + len, "ALLOW_UNSAFE=%d\n", allow_unsafe);
	len += sprintf(buf + len, "REVERT_MS=%u\n", revert_ms);
	len += sprintf(buf + len, "REG_DSP_CTRL=0x%08x\n", hw ? vrd(VOP_VP0_DSP_CTRL) : 0);
	len += sprintf(buf + len, "REG_HTOTAL_HS_END=0x%08x\n", hw ? vrd(VOP_VP0_HTOTAL_HS_END) : 0);
	len += sprintf(buf + len, "REG_VTOTAL_VS_END=0x%08x\n", hw ? vrd(VOP_VP0_VTOTAL_VS_END) : 0);
	len += sprintf(buf + len, "REG_VACT_ST_END=0x%08x\n", hw ? vrd(VOP_VP0_VACT_ST_END) : 0);
	len += sprintf(buf + len, "REG_SYS_STATUS0=0x%08x\n", hw ? vrd(VOP_SYS_STATUS0) : 0);
	if (hw)
		hw_put();
	mutex_unlock(&lock);
	return len;
}

static struct kobj_attribute a_refresh = __ATTR(refresh_mhz, 0644, refresh_mhz_show, refresh_mhz_store);
static struct kobj_attribute a_stock = __ATTR(stock_mhz, 0444, val_show, NULL);
static struct kobj_attribute a_smin = __ATTR(safe_min_mhz, 0444, val_show, NULL);
static struct kobj_attribute a_smax = __ATTR(safe_max_mhz, 0444, val_show, NULL);
static struct kobj_attribute a_min = __ATTR(min_mhz, 0444, val_show, NULL);
static struct kobj_attribute a_max = __ATTR(max_mhz, 0444, val_show, NULL);
static struct kobj_attribute a_unsafe = __ATTR(allow_unsafe, 0644, allow_unsafe_show, allow_unsafe_store);
static struct kobj_attribute a_revert = __ATTR(revert_ms, 0644, revert_ms_show, revert_ms_store);
static struct kobj_attribute a_reset = __ATTR(reset, 0200, NULL, reset_store);
static struct kobj_attribute a_info = __ATTR(info, 0444, info_show, NULL);

static struct attribute *attrs[] = {
	&a_refresh.attr, &a_stock.attr, &a_smin.attr, &a_smax.attr, &a_min.attr, &a_max.attr,
	&a_unsafe.attr, &a_revert.attr, &a_reset.attr, &a_info.attr, NULL,
};
static const struct attribute_group group = { .attrs = attrs };

static int pm_cb(struct notifier_block *nb, unsigned long ev, void *p)
{
	if (ev == PM_SUSPEND_PREPARE || ev == PM_HIBERNATION_PREPARE) {
		restore_stock_nolock_cancel();
		cancel_delayed_work_sync(&revert_work);
	}
	return NOTIFY_DONE;
}

/*
 * Backlight on wake. Deep sleep clears the PWM's registers, and its cleared output is low: full
 * brightness here, as the panel's PWM is inverted. pwm_bl sets the PWM up again when it resumes,
 * but only for a backlight that is to be lit: one a frontend had turned off before the sleep stayed
 * at full until the frontend turned it on. This runs earlier in the resume, before the panel is
 * back, and has pwm_bl turn the PWM on at its lowest level and off again (about 70 us), which
 * writes a proper off. The backlight's own settings are left as they were.
 */
static struct backlight_device *bl;
static struct platform_device *bl_pdev;

static int backlight_resume_early(struct device *dev)
{
	struct backlight_properties was;

	mutex_lock(&bl->ops_lock);
	was = bl->props;
	bl->props.power = FB_BLANK_UNBLANK;
	bl->props.fb_blank = FB_BLANK_UNBLANK;
	bl->props.state &= ~(BL_CORE_SUSPENDED | BL_CORE_FBBLANK);
	bl->props.brightness = 1;
	backlight_update_status(bl);
	bl->props.brightness = 0;
	backlight_update_status(bl);
	bl->props = was;
	mutex_unlock(&bl->ops_lock);
	return 0;
}

static const struct dev_pm_ops bl_pm = { .resume_early = backlight_resume_early };
static struct platform_driver bl_driver = {
	.driver = { .name = "basedos-backlight", .pm = &bl_pm },
};

/* Without it only the wake differs, so a failure is logged and the module stays loaded. */
static void backlight_init(void)
{
	char fn[48];

	bl = backlight_device_get_by_name("backlight");
	if (!bl) {
		pr_info("no backlight: nothing to keep dark on wake\n");
		return;
	}
	/* the backlight this was written for, seen through structures laid out as the kernel's */
	snprintf(fn, sizeof(fn), "%ps", bl->ops ? bl->ops->update_status : NULL);
	if (bl->props.max_brightness != 255 || strcmp(fn, "pwm_backlight_update_status")) {
		pr_info("another backlight (%s, max %d): left alone on wake\n", fn,
			bl->props.max_brightness);
		goto put;
	}
	if (platform_driver_register(&bl_driver))
		goto fail;
	bl_pdev = platform_device_register_simple("basedos-backlight", -1, NULL, 0);
	if (!IS_ERR(bl_pdev))
		return;
	platform_driver_unregister(&bl_driver);
fail:
	pr_info("backlight on wake: couldn't register\n");
put:
	put_device(&bl->dev);
	bl = NULL;
}

static void backlight_exit(void)
{
	if (!bl)
		return;
	platform_device_unregister(bl_pdev);
	platform_driver_unregister(&bl_driver);
	put_device(&bl->dev);
	bl = NULL;
}

static void __iomem *map_node(const char *compat, struct device_node **np_out,
			      struct device **dev_out)
{
	struct device_node *np = of_find_compatible_node(NULL, NULL, compat);
	void __iomem *p;

	if (!np) {
		pr_err("no device tree node %s\n", compat);
		return NULL;
	}
	p = of_iomap(np, 0);
	if (!p) {
		pr_err("cannot map %s\n", compat);
	} else {
		struct platform_device *pdev = of_find_device_by_node(np);

		if (!pdev) {
			pr_err("no platform device for %s\n", compat);
			iounmap(p);
			p = NULL;
		} else {
			*dev_out = &pdev->dev;
		}
	}
	if (np_out && p)
		*np_out = np;
	else
		of_node_put(np);
	return p;
}

static int __init panel_init(void)
{
	struct device_node *vnp = NULL, *dnp = NULL;
	int ret;

	vop = map_node("rockchip,rk3576-vop", &vnp, &vop_dev);
	if (!vop)
		return -ENODEV;
	dsi = map_node("rockchip,rk3576-mipi-dsi2", &dnp, &dsi_dev);
	if (!dsi) {
		of_node_put(vnp);
		ret = -ENODEV;
		goto err_vop;
	}
	dclk = of_clk_get_by_name(vnp, "dclk_vp0");
	of_node_put(vnp);
	if (IS_ERR(dclk)) {
		ret = PTR_ERR(dclk);
		pr_err("no dclk_vp0 clock (%d)\n", ret);
		goto err_dsi;
	}
	INIT_DELAYED_WORK(&revert_work, revert_fn);
	kobj = kobject_create_and_add(SYSFS_DIR, kernel_kobj);
	if (!kobj) {
		ret = -ENOMEM;
		goto err_clk;
	}
	ret = sysfs_create_group(kobj, &group);
	if (ret)
		goto err_kobj;
	pm_nb.notifier_call = pm_cb;
	ret = register_pm_notifier(&pm_nb);
	if (ret)
		goto err_sysfs;

	mutex_lock(&lock);
	if (hw_get() == 0) {
		match_boot_timing(dnp);
		if (sync_state() == 0)
			pr_info("loaded: stock vtotal %u, vfp %u, pclk %lu Hz, %u mHz\n",
				stock_vtotal, stock_vfp, clk_get_rate(dclk),
				rate_mhz(clk_get_rate(dclk), live_htotal(), stock_vtotal));
		else
			pr_info("loaded: video port 0 is off, stock timing is captured on first use\n");
		hw_put();
	} else {
		pr_info("loaded: display is powered down, stock timing is captured on first use\n");
	}
	mutex_unlock(&lock);
	of_node_put(dnp);
	backlight_init();
	return 0;

err_sysfs:
	sysfs_remove_group(kobj, &group);
err_kobj:
	kobject_put(kobj);
err_clk:
	clk_put(dclk);
err_dsi:
	of_node_put(dnp);
	iounmap(dsi);
	put_device(dsi_dev);
err_vop:
	iounmap(vop);
	put_device(vop_dev);
	return ret;
}

static void __exit panel_exit(void)
{
	backlight_exit();
	/* The files first: a write in between could set a rate, and its timer, again. */
	sysfs_remove_group(kobj, &group);
	unregister_pm_notifier(&pm_nb);
	restore_stock_nolock_cancel();
	cancel_delayed_work_sync(&revert_work);
	kobject_put(kobj);
	clk_put(dclk);
	iounmap(dsi);
	iounmap(vop);
	put_device(dsi_dev);
	put_device(vop_dev);
	pr_info("unloaded\n");
}

module_init(panel_init);
module_exit(panel_exit);

MODULE_DESCRIPTION("BasedOS: panel refresh rate and backlight on wake for the GKD 350H Ultra (RK3576 VOP2 + DSI2)");
MODULE_AUTHOR("BasedOS");
MODULE_LICENSE("GPL");
