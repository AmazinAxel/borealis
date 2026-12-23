// m: system monitor, the btop subset actually used, everything hardcoded (nord, °F, base-10 sizes, 1 s ticks).
// Boxes ¹cpu ²mem+disks ³net ⁴proc ⁵gpu (off until 5) fit the terminal: when it's too small they drop proc, net, gpu, mem
// (the box last toggled on goes last). cpu/gpu stats sit above their graph (─) with rows to spare, else right of it (│).
// Keys: q ^C quit · 1-5 toggle box · j/k ↑/↓ move · d/u PgDn/PgUp page · g/G Home/End first/last · Esc closes details, then deselects
//       Enter details of the selected process · h/l ←/→ sort column · r reverse · e tree, cgroups, list · / filter (Enter keeps, Esc clears)
//       cgroups: each cgroup v2 directory with its processes, its kernel accounting and min/max since first seen; named after its
//       processes' user (getpwuid: systemd's userdb names service and container uids), net of their own network namespace
//       s signal menu (j/k pick, Enter sends) · t SIGTERM · K SIGKILL (y confirms)
// Event-driven: one poll on tty, signalfd (resize/exit), timerfd (tick), /proc/self/mounts (disk list changes).
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/ioctl.h>
#include <sys/quota.h>
#include <sys/syscall.h>
#include <sys/resource.h>
#include <sys/signalfd.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/timerfd.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <stddef.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <linux/inet_diag.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <linux/sock_diag.h>
#include <linux/tcp.h>

typedef uint64_t u64;
#define HN 512 // history ring, ≥ widest graph
#define HM (HN - 1)
#define MAXDISK 16
#define MIN(a, b) ((a) < (b) ? (a) : (b))
#define MAX(a, b) ((a) > (b) ? (a) : (b))
static const char *const disk_exclude[] = {"/nix", "/nix/var/nix/builds", "/boot"};

// ── output: draw into a cell grid, send only cells that changed since the last frame ───────────────────
static char ob[1 << 18];
static size_t on;
static void flush(void) {
	for (size_t o = 0; o < on;) { ssize_t n = write(1, ob + o, on - o); if (n <= 0) break; o += n; }
	on = 0;
}
// writes into ob check room themselves, so they copy with __builtin_memcpy: fortify can't size ob + on at compile time and
// would turn each small constant copy into a __memcpy_chk call
static inline void raw(const char *s, size_t n) { if (on + n > sizeof ob) flush(); __builtin_memcpy(ob + on, s, n); on += n; }
static struct { char s[3]; uint8_t n; } d255[256]; // "0".."255" and their lengths (grad_init)
static char *num(char *p, unsigned v) { // decimal at p (room for 10); below 256 a 4-byte copy from the table
	if (v < 256) { __builtin_memcpy(p, &d255[v], 4); return p + d255[v].n; }
	char b[10]; int i = 10; do b[--i] = '0' + v % 10; while (v /= 10); __builtin_memcpy(p, b + i, 10 - i); return p + 10 - i;
}
enum { N1 = 0x3b4252, N2 = 0x434c5e, N3 = 0x4c566a, N4 = 0xd8dee9, N6 = 0xeceff4, N7 = 0x8fbcbb,
	N8 = 0x88c0d0, N9 = 0x81a1c1, N10 = 0x5e81ac, N11 = 0xbf616a, N13 = 0xebcb8b, N14 = 0xa3be8c, N15 = 0xb48ead };
#define DEF 0xff000000u // terminal default color
typedef struct { uint32_t fg, bg; char g[4]; uint8_t n, at, pad[2]; } Cell; // at: 1 bold, 2 reverse // n: glyph bytes, 0 = never sent; g zero-padded
_Static_assert(sizeof(Cell) == 16, "frame_end compares cells as two u64: pad is always 0"); // pad: never written, 0 from frame_begin/calloc
static int same(const Cell *a, const Cell *b) { u64 x[2], y[2]; memcpy(x, a, 16); memcpy(y, b, 16); return !((x[0] ^ y[0]) | (x[1] ^ y[1])); }
static Cell *back, *front;
static int W, H, cx, cy, gw, gh; // gw x gh: grid size the buffers were made for
static uint32_t cur_fg = DEF, cur_bg = DEF;
static uint8_t cur_at;
static void fg(uint32_t c) { cur_fg = c; }
static void bg(uint32_t c) { cur_bg = c; }
static void mv(int y, int x) { cy = y - 1; cx = x - 1; }
static inline int glen(unsigned char c) { return c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4; } // utf-8 bytes from the lead byte
static inline void setc(Cell *e, const char *s, int l, uint32_t f, uint32_t b, uint8_t at) {
	e->fg = f; e->bg = b; e->at = at; e->n = l;
	e->g[0] = s[0]; e->g[1] = l > 1 ? s[1] : 0; e->g[2] = l > 2 ? s[2] : 0; e->g[3] = l > 3 ? s[3] : 0; // padded: frame_end compares all 4
}
static void out(const char *s, size_t n) { // utf-8 glyphs at the cursor, clipped to the grid
	Cell *row = (unsigned)cy < (unsigned)H ? back + cy * W : 0;
	for (size_t i = 0; i < n;) {
		unsigned char c = s[i]; int l = 1, ctl = c < 0x20 || c == 0x7f; // control bytes (a process name can hold any) would run as escape sequences: shown as ?
		if (c >= 0x80) { // so would one hidden behind a lead byte: a broken sequence is a ? too, a stray continuation byte nothing (as cells() counts them)
			if (c < 0xC0) { i++; continue; }
			int e = glen(c); if (i + e > n) break;
			while (l < e && (s[i + l] & 0xC0) == 0x80) l++;
			ctl = l < e || c < 0xC2 || c > 0xF4 || (c == 0xC2 && (unsigned char)s[i + 1] < 0xA0);
		}
		if (row && (unsigned)cx < (unsigned)W) setc(row + cx, ctl ? "?" : s + i, ctl ? 1 : l, cur_fg, cur_bg, cur_at);
		cx++; i += l;
	}
}
static inline void put(const char *g) { // one whole glyph: out() without its loop and strlen (bars, meters, borders)
	if ((unsigned)cy < (unsigned)H && (unsigned)cx < (unsigned)W) setc(back + cy * W + cx, g, glen(*g), cur_fg, cur_bg, cur_at);
	cx++;
}
static void outs(const char *s) { out(s, strlen(s)); }
static void outf(const char *f, ...) {
	char b[256]; va_list a; va_start(a, f); int n = vsnprintf(b, sizeof b, f, a); va_end(a);
	if (n > 0) out(b, MIN(n, (int)sizeof b - 1));
}
static void erase(int n) { while (n-- > 0) put(" "); }
static void sgr(int bgnd, uint32_t c) {
	if (c == DEF) { raw(bgnd ? "\x1b[49m" : "\x1b[39m", 5); return; }
	if (on + 7 + 3 * 11 > sizeof ob) flush();
	char *p = ob + on; __builtin_memcpy(p, bgnd ? "\x1b[48;2;" : "\x1b[38;2;", 7);
	p = num(p + 7, c >> 16); *p++ = ';'; p = num(p, c >> 8 & 255); *p++ = ';'; p = num(p, c & 255); *p++ = 'm'; on = p - ob;
}
// light terminal background (OSC 11 at start, then mode 2031 reports): light grays on the default background become Polar Night, by lightness
static int light;
static uint32_t ink(const Cell *b) {
	uint32_t c = b->fg;
	if (!light || c == DEF || b->bg != DEF || b->at & 2) return c;
	int r = c >> 16, g = c >> 8 & 255, l = c & 255, hi = MAX(r, MAX(g, l)), lo = MIN(r, MIN(g, l)), y = (2 * r + 5 * g + l) / 8;
	if (hi - lo > 0x30 || y < 0x60) return c; // colored or already dark: readable as is
	int t = (y - 0x60) * 256 / (0xef - 0x60); t = MIN(t, 256);
	uint32_t a = 0x4c566a, z = 0x2e3440, o = 0; // nord3 → nord0
	for (int s = 0; s < 24; s += 8) { int x = a >> s & 255, w = z >> s & 255; o |= (uint32_t)(x + (w - x) * t / 256) << s; }
	return o;
}
static void frame_begin(void) {
	if (gw != W || gh != H) { // resized: fresh buffers, front all unsent so every cell repaints
		gw = W; gh = H; free(back); free(front);
		back = malloc(sizeof *back * (W * H + 1)); front = calloc(W * H + 1, sizeof *front);
	}
	static const Cell blank = {DEF, DEF, " ", 1, 0, {0, 0}}; u64 v[2]; memcpy(v, &blank, 16);
	for (Cell *b = back, *e = back + W * H; b < e; b++) memcpy(b, v, 16); // one 16-byte store per cell
	cur_fg = cur_bg = DEF; cur_at = 0;
}
static void frame_end(void) {
	uint32_t tf = DEF, tb = DEF; uint8_t tat = 0; int ty = -1, tx = -1; // terminal state
	raw("\x1b[?2026h\x1b[0m", 12);
	Cell *b = back, *f = front;
	for (int y = 0, h = H, w = W; y < h; y++) for (int x = 0; x < w; x++, b++, f++) {
		if (!x && !memcmp(f, b, w * sizeof *b)) { b += w; f += w; break; } // whole row unchanged: one vectorized compare
		if (same(f, b)) continue; // unchanged
		int blank = b->n == 1 && b->g[0] == ' ' && b->bg == DEF && !b->at; // fg of a default blank is invisible
		if (blank && !memcmp(f->g, b->g, 4) && f->n == 1 && f->bg == DEF && !f->at) continue;
		if (ty != y || tx != x) { // cursor move
			if (on + 2 + 2 * 11 > sizeof ob) flush();
			char *p = ob + on; *p++ = 27; *p++ = '['; p = num(p, y + 1); *p++ = ';'; p = num(p, x + 1); *p++ = 'H'; on = p - ob;
		}
		if (b->at != tat) { raw("\x1b[22;27m", 8); if (b->at & 1) raw("\x1b[1m", 4); if (b->at & 2) raw("\x1b[7m", 4); tat = b->at; }
		uint32_t ef = ink(b); if (!blank && ef != tf) { sgr(0, ef); tf = ef; }
		if (b->bg != tb) { sgr(1, b->bg); tb = b->bg; }
		if (on + 4 > sizeof ob) flush();
		__builtin_memcpy(ob + on, b->g, 4); on += b->n; *f = *b; ty = y; tx = x + 1; // all 4 bytes (a constant-size copy), n of them kept
	}
	raw("\x1b[?2026l", 8); flush();
}
enum { G_USE, G_UP, G_DN, NG };
static uint32_t gt[NG][101];
static uint32_t lerp(uint32_t a, uint32_t b, int t, int n) { uint32_t c = 0; for (int s = 0; s < 24; s += 8) { int x = a >> s & 255, y = b >> s & 255; c |= (uint32_t)(x + (y - x) * t / n) << s; } return c; }
static void grad_init(void) { // nord stops at 0/33/67/100%, blended between; and the 0..255 table
	for (int v = 0; v < 256; v++) { int n = 0; if (v >= 100) d255[v].s[n++] = '0' + v / 100; if (v >= 10) d255[v].s[n++] = '0' + v / 10 % 10; d255[v].s[n++] = '0' + v % 10; d255[v].n = n; }
	static const uint32_t st[NG][4] = {{N10, N9, N8, N6}, {N10, N9, N8, N6}, {N7, N7, N8, N6}};
	for (int g = 0; g < NG; g++) for (int i = 0; i <= 100; i++) { int k = MIN(i * 3 / 100, 2); gt[g][i] = lerp(st[g][k], st[g][k + 1], i * 3 - k * 100, 100); }
}

// text clipped to w cells (utf-8 aware), returns cells written
static int cells(const char *s) { int c = 0; for (; *s; s++) c += (*s & 0xC0) != 0x80; return c; }
static int text(int y, int x, int w, const char *s) {
	if (w <= 0) return 0;
	const char *p = s; int c = 0;
	for (; *p; p++) if ((*p & 0xC0) != 0x80 && c++ == w) break;
	if (c > w) c = w;
	mv(y, x); out(s, p - s); return c;
}
static void rtext(int y, int xe, int w, const char *s) { int n = MIN(cells(s), w); text(y, xe - n + 1, n, s); } // ends at column xe

static const char *const blk[9] = {" ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"};
static void meter(int y, int x, int w, int pct, int g) {
	if (w <= 0) return;
	int f = (pct * w + 50) / 100; mv(y, x);
	for (int i = 0; i < w; i++) { fg(i < f ? gt[g][w > 1 ? i * 100 / (w - 1) : 100] : N2); put("■"); }
}
static const char *const ublk[9] = {" ", "▔", "🮂", "🮃", "▀", "🮄", "🮅", "🮆", "█"}; // upper eighths (U+1FB82..86: legacy computing)
// v: w values 0..100, oldest first. bars stand on the bottom row, or (down) hang from the top row in upper blocks,
// background transparent. each cell colored by how far it reaches: smooth, not banded per row
static void bars(int y, int x, int w, int h, const uint8_t *v, int g, int down) { // w <= HN
	const char *const *gl = down ? ublk : blk; int lv[HN]; uint32_t col[9];
	for (int i = 0; i < w; i++) lv[i] = 1 + (v[i] * (h * 8 - 1) + 99) / 100; // eighths each column reaches
	for (int r = 0; r < h; r++) {
		int base = (down ? r : h - 1 - r) * 8; mv(y + r, x);
		for (int l = 0; l <= 8; l++) col[l] = gt[g][(base + MAX(l, 1)) * 100 / (h * 8)]; // this row's color per level
		Cell *row = (unsigned)cy < (unsigned)H ? back + cy * W : 0; uint32_t bk = cur_bg; uint8_t at = cur_at; int c0 = cx, gw = W, l = 0;
		for (int i = 0; i < w; i++) { // put() per cell, with the row, clip and attributes held in locals
			l = lv[i] - base; l = l < 0 ? 0 : l > 8 ? 8 : l;
			if (row && (unsigned)(c0 + i) < (unsigned)gw) setc(row + c0 + i, gl[l], glen(*gl[l]), col[l], bk, at);
		}
		if (w > 0) cx = c0 + w, cur_fg = col[l]; // where put() leaves the cursor and color
	}
}
static void graph(int y, int x, int w, int h, const uint8_t *v, int g) { bars(y, x, w, h, v, g, 0); }
static void graph_down(int y, int x, int w, int h, const uint8_t *v, int g) { bars(y, x, w, h, v, g, 1); }
static void spark(int y, int x, int w, const uint8_t *v, int g) {
	mv(y, x);
	for (int i = 0; i < w; i++) { int l = 1 + (v[i] * 7 + 99) / 100; /* ▁ baseline even at 0 */ fg(gt[g][v[i]]); put(blk[l]); }
}

// printf's %u, %.0f and %.1f for the per-row columns, without printf: same digits, same rounding (the exact binary value,
// half to even). fix1 rounds 10d exactly: d*8 and d*2 are exact, TwoSum gives the error of their rounded sum
static char *utoa(char *b, u64 v) { char t[20]; int n = 0; do t[n++] = '0' + v % 10; while (v /= 10); while (n) *b++ = t[--n]; *b = 0; return b; }
static char *itoa(char *b, long long v) { if (v < 0) *b++ = '-'; return utoa(b, v < 0 ? -(u64)v : (u64)v); }
static u64 rhe(double t, double e) { // t + e (e: the tiny exact error of t) rounded half to even, 0 <= t < 2^52
	u64 i = (u64)t; double f = t - (double)i; // exact
	if (f == 0.5) return e > 0 || (!e && i & 1) ? i + 1 : i; // t can only land on .5 from either side or exactly on it
	return i + (f > 0.5);
}
static char *fix0(char *b, double d) { return utoa(b, rhe(d, 0)); } // 0 <= d < 2^52
static char *fix1(char *b, double d) { // 0 <= d < 2^48
	double x = d * 8, y = d * 2, t = x + y, z = t - x; u64 q = rhe(t, (x - (t - z)) + (y - z));
	b = utoa(b, q / 10); *b++ = '.'; *b++ = '0' + q % 10; *b = 0; return b;
}
static void size_s(char *b, u64 v) { // base 10, 4 cells: 812B 5.9G 512M
	static const char u[] = "BKMGTP"; double d = v; int i = 0;
	while (d >= 999.5 && i < 5) d /= 1000, i++;
	b = !i ? utoa(b, (unsigned)v) : d < 9.95 ? fix1(b, d) : fix0(b, d);
	b[0] = u[i]; b[1] = 0;
}
static void rw_s(char *s, u64 r, u64 w) { // "↓read ↑write" per second, 11 cells, each half blank when idle
	char a[16] = "", b[16] = ""; if (r) size_s(a, r); if (w) size_s(b, w);
	sprintf(s, "%s%4s %s%4s", r ? "↓" : " ", a, w ? "↑" : " ", b);
}

// ── sources ─────────────────────────────────────────────────────────────────────────────────────────
static int openr(const char *p) { return open(p, O_RDONLY | O_CLOEXEC); }
static int rd(int fd, char *b, int n) { ssize_t r = fd < 0 ? -1 : pread(fd, b, n - 1, 0); r = r < 0 ? 0 : r; b[r] = 0; return r; }
static int rdall(int fd, char *b, int n) { int o = 0; for (ssize_t r; o < n - 1 && (r = pread(fd, b + o, n - 1 - o, o)) > 0;) o += r; b[o] = 0; return o; } // for lists: the kernel hands out a page at most per read
static long long rnum(int fd) { char b[32]; return rd(fd, b, sizeof b) ? strtoll(b, 0, 10) : -1; }
static u64 dec(const char *s) { u64 v = 0; while ((unsigned)(*s - '0') < 10) v = v * 10 + (*s++ - '0'); return v; } // unsigned field: strtoull minus its locale and sign handling

static int ns; // ns: samples taken; ring slot of the newest is (ns-1)&HM
static long hz, pagesz;
static double clk(clockid_t c) { struct timespec t; clock_gettime(c, &t); return t.tv_sec + t.tv_nsec / 1e9; } // vdso: no syscall
static double dt, last_t; // seconds since previous sample

// cpu
static int ncpu, fd_stat, fd_freq = -1, fd_temp = -1;
static u64 *ct, *ci, dtot; // previous total/idle jiffies per line ([0] = all), aggregate delta
static uint8_t *cpct, *chist; // percent per line, history per line
static int temp_c = -1, freq_mhz;
static int steal_pct, steal_seen; static u64 steal0; // steal: % of cpu time the hypervisor ran others; shown once seen
static double upt; // seconds since boot: /proc/uptime's clock
static void s_cpu(void) {
	static char b[1 << 15]; rd(fd_stat, b, sizeof b);
	for (char *p = b; !strncmp(p, "cpu", 3);) {
		p += 3; int i = *p == ' ' ? 0 : (int)strtol(p, &p, 10) + 1;
		u64 f[8]; for (int k = 0; k < 8; k++) f[k] = strtoull(p, &p, 10);
		u64 idle = f[3] + f[4], tot = 0; for (int k = 0; k < 8; k++) tot += f[k];
		if (i <= ncpu) {
			u64 d = tot - ct[i], di = idle - ci[i];
			if (!i) { dtot = d; u64 st = f[7] - MIN(f[7], steal0); steal_pct = d ? (int)(st * 100 / d) : 0; steal0 = f[7]; steal_seen |= steal_pct > 0; }
			cpct[i] = d ? (d - MIN(di, d)) * 100 / d : 0; ct[i] = tot; ci[i] = idle;
			chist[i * HN + (ns & HM)] = cpct[i];
		}
		if (!(p = strchr(p, '\n'))) break;
		p++;
	}
	long long t = rnum(fd_temp); temp_c = t < 0 ? -1 : (int)(t / 1000);
	t = rnum(fd_freq); freq_mhz = t < 0 ? 0 : (int)(t / 1000);
	upt = clk(CLOCK_BOOTTIME);
}
static int sysfs_name(const char *path, char *b, int n) { // a one-line sysfs file (hwmon name, thermal type), newline cut
	int fd = openr(path), r = rd(fd, b, n); if (fd >= 0) close(fd);
	if (r && b[r - 1] == '\n') b[--r] = 0;
	return r;
}
static void cpu_init(void) {
	ncpu = (int)sysconf(_SC_NPROCESSORS_CONF);
	ct = calloc(ncpu + 1, sizeof *ct); ci = calloc(ncpu + 1, sizeof *ci);
	cpct = calloc(ncpu + 1, 1); chist = calloc((size_t)(ncpu + 1) * HN, 1);
	fd_stat = openr("/proc/stat");
	fd_freq = openr("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq");
	char p[300], n[64]; DIR *d = opendir("/sys/class/hwmon"); struct dirent *e;
	while (d && fd_temp < 0 && (e = readdir(d))) { // package temp: coretemp/k10temp/zenpower temp1
		if (e->d_name[0] == '.') continue;
		snprintf(p, sizeof p, "/sys/class/hwmon/%s/name", e->d_name);
		if (sysfs_name(p, n, sizeof n) && (!strcmp(n, "coretemp") || !strcmp(n, "k10temp") || !strcmp(n, "zenpower") || !strcmp(n, "cpu_thermal"))) {
			snprintf(p, sizeof p, "/sys/class/hwmon/%s/temp1_input", e->d_name); fd_temp = openr(p);
		}
	}
	if (d) closedir(d);
	if (fd_temp < 0 && (d = opendir("/sys/class/thermal"))) { // x86_pkg_temp, else the first zone (arm)
		int first = -1;
		while ((e = readdir(d))) {
			if (strncmp(e->d_name, "thermal_zone", 12)) continue;
			snprintf(p, sizeof p, "/sys/class/thermal/%s/type", e->d_name); sysfs_name(p, n, sizeof n);
			snprintf(p, sizeof p, "/sys/class/thermal/%s/temp", e->d_name);
			if (!strcmp(n, "x86_pkg_temp")) { if (first >= 0) close(first); first = -2; fd_temp = openr(p); break; }
			if (first == -1) first = openr(p);
		}
		if (first >= 0) fd_temp = first;
		closedir(d);
	}
}

// mem + disks
static int fd_mem, fd_mounts, fd_dstat, fd_vm, fd_psi;
static u64 sw_in, sw_out, sw_inr, sw_outr; // pages swapped in/out (cumulative), bytes per second
static double psi_some, psi_full, psi_some0, psi_full0; // /proc/pressure/memory avg10 some/full, percent; 0: previous tick
static u64 m_tot, m_free, m_avail, m_cache, sw_tot, sw_free;
typedef struct { char name[32], mnt[256], dev[32]; u64 tot, used, itot, iused, rr, wr, rs, ws, ioh[HN]; } Disk; // ioh: read+write per second
static Disk dk[MAXDISK];
static int nd;
static int psi_on(void) { return fd_psi >= 0 && (psi_some > 0 || psi_full > 0); } // the row hides at 0/0
static char srcs[MAXDISK][256];
static void s_mem(void) {
	static char b[8192]; rd(fd_mem, b, sizeof b);
	static const struct { const char *k; u64 *v; } f[] = {{"MemTotal:", &m_tot}, {"MemFree:", &m_free},
		{"MemAvailable:", &m_avail}, {"Cached:", &m_cache}, {"SwapTotal:", &sw_tot}, {"SwapFree:", &sw_free}};
	for (char *p = b; p && *p; p = strchr(p, '\n'), p = p ? p + 1 : 0)
		for (unsigned i = 0; i < sizeof f / sizeof *f; i++)
			if (!strncmp(p, f[i].k, strlen(f[i].k))) *f[i].v = strtoull(p + strlen(f[i].k), 0, 10) * 1024;
	static char v[1 << 14]; rd(fd_vm, v, sizeof v); char *q; // swap traffic, in pages
	u64 in = (q = strstr(v, "\npswpin ")) ? strtoull(q + 8, 0, 10) : 0, ou = (q = strstr(v, "\npswpout ")) ? strtoull(q + 9, 0, 10) : 0;
	if (dt > 0) sw_inr = (u64)((in - MIN(in, sw_in)) * pagesz / dt), sw_outr = (u64)((ou - MIN(ou, sw_out)) * pagesz / dt);
	sw_in = in; sw_out = ou;
	char pb[256]; // pressure: share of the last 10 s some / all tasks stalled on memory
	if (fd_psi >= 0 && rd(fd_psi, pb, sizeof pb)) { psi_some0 = psi_some; psi_full0 = psi_full; psi_some = (q = strstr(pb, "some avg10=")) ? strtod(q + 11, 0) : 0; psi_full = (q = strstr(pb, "full avg10=")) ? strtod(q + 11, 0) : 0; }
}
static void unesc(char *s) { // the mount table's \040 (space), \011, \012, \134
	char *o = s;
	for (; *s; s++) if (*s == '\\' && s[1] && s[2] && s[3]) *o++ = (char)((s[1] - '0') << 6 | (s[2] - '0') << 3 | (s[3] - '0')), s += 3; else *o++ = *s;
	*o = 0;
}
static void disks_scan(void) { // block-device mounts (+ "/" even on tmpfs), first mount per device, minus excludes
	static char b[1 << 16]; rdall(fd_mounts, b, sizeof b); nd = 0;
	for (char *l = b; *l && nd < MAXDISK;) {
		char *e = strchr(l, '\n'); if (e) *e = 0;
		char src[256], mnt[256], type[64];
		if (sscanf(l, "%255s %255s %63s", src, mnt, type) == 3) {
				unesc(mnt);
			int ok = !strcmp(mnt, "/") || (!strncmp(src, "/dev/", 5) && strncmp(src, "/dev/loop", 9)) || !strcmp(type, "zfs") || !strcmp(type, "bcachefs");
			for (unsigned i = 0; ok && i < sizeof disk_exclude / sizeof *disk_exclude; i++) ok = strcmp(mnt, disk_exclude[i]);
			for (int i = 0; ok && i < nd; i++) ok = strcmp(dk[i].mnt, mnt) && (strcmp(srcs[i], src) || !strcmp(mnt, "/"));
			if (ok) {
				Disk *d = &dk[nd]; memset(d, 0, sizeof *d); snprintf(srcs[nd], 256, "%s", src);
				snprintf(d->mnt, sizeof d->mnt, "%s", mnt);
				const char *base = strrchr(mnt, '/'); snprintf(d->name, sizeof d->name, "%s", strcmp(mnt, "/") ? base + 1 : "/");
				char real[PATH_MAX];
				if (!strncmp(src, "/dev/", 5) && realpath(src, real)) snprintf(d->dev, sizeof d->dev, "%s", strrchr(real, '/') + 1);
				nd++;
			}
		}
		if (!e) break;
		l = e + 1;
	}
}
static void s_disks(void) {
	static char b[1 << 16]; rdall(fd_dstat, b, sizeof b);
	for (int i = 0; i < nd; i++) {
		Disk *d = &dk[i]; struct statvfs v;
		if (!statvfs(d->mnt, &v)) { d->tot = (u64)v.f_blocks * v.f_frsize; d->used = d->tot - (u64)v.f_bfree * v.f_frsize; }
		else v.f_files = v.f_ffree = 0;
		d->itot = v.f_files; d->iused = v.f_files - MIN(v.f_ffree, v.f_files);
		if (!d->dev[0]) continue;
		char pat[40]; int pl = snprintf(pat, sizeof pat, " %s ", d->dev);
		char *p = strstr(b, pat); if (!p) continue;
		p += pl; u64 f[7]; for (int k = 0; k < 7; k++) f[k] = strtoull(p, &p, 10);
		u64 rs = f[2], ws = f[6];
		if (d->rs && dt > 0) d->rr = (u64)((rs - d->rs) * 512 / dt), d->wr = (u64)((ws - d->ws) * 512 / dt);
		d->rs = rs; d->ws = ws; d->ioh[ns & HM] = d->rr + d->wr;
	}
}

// net: the busiest interface
static int fd_net;
static char ifname[32];
static u64 n_rx, n_tx, n_up, n_dn, n_upk, n_dnk, uph[HN], dnh[HN]; // k: peak since start
static void s_net(void) {
	static char b[1 << 14]; rdall(fd_net, b, sizeof b);
	char best[32] = ""; u64 brx = 0, btx = 0;
	char *p = strchr(b, '\n'); p = p ? strchr(p + 1, '\n') : 0;
	while (p && *++p) {
		char *c = strchr(p, ':'); if (!c) break;
		char *s = p; while (*s == ' ') s++;
		int l = MIN((int)(c - s), 31); char nm[32]; memcpy(nm, s, l); nm[l] = 0;
		c++; u64 f[9]; for (int k = 0; k < 9; k++) f[k] = strtoull(c, &c, 10);
		if (strcmp(nm, "lo") && f[0] + f[8] >= brx + btx) { strcpy(best, nm); brx = f[0]; btx = f[8]; }
		p = strchr(c, '\n');
	}
	if (strcmp(best, ifname) || dt <= 0) n_up = n_dn = 0;
	else { n_dn = brx >= n_rx ? (u64)((brx - n_rx) / dt) : 0; n_up = btx >= n_tx ? (u64)((btx - n_tx) / dt) : 0; }
	if (strcmp(best, ifname)) n_upk = n_dnk = 0;
	n_upk = MAX(n_upk, n_up); n_dnk = MAX(n_dnk, n_dn);
	strcpy(ifname, best); n_rx = brx; n_tx = btx;
	uph[ns & HM] = n_up; dnh[ns & HM] = n_dn;
}

// gpu: amdgpu sysfs, nvidia through nvml dlopened only when /dev/nvidiactl exists
static int gpu, g_util, g_temp = -1, g_watt = -1, fd_gbusy = -1, fd_gvu = -1, fd_gvt = -1, fd_gtemp = -1, fd_gpwr = -1;
static u64 g_vu, g_vt;
static uint8_t ghist[HN];
typedef struct { unsigned gpu, memory; } NvU;
typedef struct { unsigned long long total, free, used; } NvM;
static void *nvd;
static int (*nv_util)(void *, NvU *), (*nv_mem)(void *, NvM *), (*nv_temp)(void *, int, unsigned *), (*nv_pwr)(void *, unsigned *);
static void gpu_init(void) {
	if (!access("/dev/nvidiactl", F_OK)) {
		void *l = dlopen("libnvidia-ml.so.1", RTLD_LAZY);
		if (!l) l = dlopen("/run/opengl-driver/lib/libnvidia-ml.so.1", RTLD_LAZY);
		int (*init)(void) = l ? (int (*)(void))dlsym(l, "nvmlInit_v2") : 0;
		int (*get)(unsigned, void **) = l ? (int (*)(unsigned, void **))dlsym(l, "nvmlDeviceGetHandleByIndex_v2") : 0;
		nv_util = l ? (int (*)(void *, NvU *))dlsym(l, "nvmlDeviceGetUtilizationRates") : 0;
		nv_mem = l ? (int (*)(void *, NvM *))dlsym(l, "nvmlDeviceGetMemoryInfo") : 0;
		nv_temp = l ? (int (*)(void *, int, unsigned *))dlsym(l, "nvmlDeviceGetTemperature") : 0;
		nv_pwr = l ? (int (*)(void *, unsigned *))dlsym(l, "nvmlDeviceGetPowerUsage") : 0;
		if (init && get && nv_util && nv_mem && nv_temp && nv_pwr && !init() && !get(0, &nvd)) {
			gpu = 2;
			return;
		}
	}
	char p[300]; long long best = 0;
	for (int c = 0; c < 8; c++) { // amdgpu with the most vram (discrete over integrated)
		snprintf(p, sizeof p, "/sys/class/drm/card%d/device/mem_info_vram_total", c);
		int fd = openr(p); long long t = rnum(fd); if (fd >= 0) close(fd);
		if (t <= best) continue;
		snprintf(p, sizeof p, "/sys/class/drm/card%d/device/gpu_busy_percent", c);
		int bf = openr(p); if (bf < 0) continue;
		best = t; gpu = 1;
		if (fd_gbusy >= 0) close(fd_gbusy), close(fd_gvu), close(fd_gvt), close(fd_gtemp), close(fd_gpwr);
		fd_gbusy = bf; fd_gtemp = fd_gpwr = -1;
		snprintf(p, sizeof p, "/sys/class/drm/card%d/device/mem_info_vram_used", c); fd_gvu = openr(p);
		snprintf(p, sizeof p, "/sys/class/drm/card%d/device/mem_info_vram_total", c); fd_gvt = openr(p);
		snprintf(p, sizeof p, "/sys/class/drm/card%d/device/hwmon", c);
		DIR *d = opendir(p); struct dirent *e;
		while (d && (e = readdir(d))) if (e->d_name[0] != '.') {
			snprintf(p, sizeof p, "/sys/class/drm/card%d/device/hwmon/%s/temp1_input", c, e->d_name); fd_gtemp = openr(p);
			snprintf(p, sizeof p, "/sys/class/drm/card%d/device/hwmon/%s/power1_average", c, e->d_name); fd_gpwr = openr(p);
			if (fd_gpwr < 0) { snprintf(p, sizeof p, "/sys/class/drm/card%d/device/hwmon/%s/power1_input", c, e->d_name); fd_gpwr = openr(p); }
			break;
		}
		if (d) closedir(d);
	}
}
static void s_gpu(void) {
	if (gpu == 2) {
		NvU u = {0}; NvM m = {0}; unsigned t = 0, w = 0;
		nv_util(nvd, &u); nv_mem(nvd, &m);
		g_util = u.gpu; g_vu = m.used; g_vt = m.total;
		g_temp = nv_temp(nvd, 0, &t) ? -1 : (int)t; g_watt = nv_pwr(nvd, &w) ? -1 : (int)(w / 1000);
	} else if (gpu == 1) {
		g_util = (int)rnum(fd_gbusy); g_vu = rnum(fd_gvu); g_vt = rnum(fd_gvt);
		long long t = rnum(fd_gtemp), w = rnum(fd_gpwr);
		g_temp = t < 0 ? -1 : (int)(t / 1000); g_watt = w < 0 ? -1 : (int)(w / 1000000);
	}
	g_util = g_util < 0 ? 0 : MIN(g_util, 100); ghist[ns & HM] = g_util;
}

// processes (kernel threads hidden)
typedef struct { int pid, ppid, thr, kid, sib, fd, iofd, cgfd, cg, uid; u64 ticks, rss, start, ior, iow, rr, wr, nr, nt; float cpu; char st, comm[16], name[64], keep; } P; // nr/nt: tcp bytes/s in/out
static P *ps, *pp; // current, previous (both pid-ascending: /proc lists pids in order)
static int np, npp, pcap;
static int proc_on, io_on, net_on, pns = -2; // ns of the last process scan: skipped while the proc box is hidden
static int det, det_pid; // Enter: detail view of the selected process
static int procfd = -1; // /proc, open from the first process scan
static void det_record(int fresh);
static int det_n, det_due; // samples in det_cpu/io/net; due: a new target, recorded before the next draw
static void close3(int fd, int iofd, int cgfd) { if (fd >= 0) close(fd); if (iofd >= 0) close(iofd); if (cgfd >= 0) close(cgfd); }
static void pclose_(P *p) { close3(p->fd, p->iofd, p->cgfd); }
static int cgmode; // cgroup tree shown: processes read their cgroup
static int cg_of(P *p, const P *prev); // its cgroup (index), from /proc/<pid>/cgroup
// full program name: comm is cut at 15, so argv[0]'s basename when it extends comm or comm is a nix wrapper; wrappers
// (.x-wrapped_) shown as x. any other comm is the name as is, its cmdline (a read of the process's memory) left unread
static void proc_name(int df, const char *pid, const char *comm, char *out) {
	size_t cl = strlen(comm);
	if (cl != 15 && comm[0] != '.') { memcpy(out, comm, cl + 1); return; }
	char path[32], b[256]; snprintf(path, sizeof path, "%s/cmdline", pid);
	int fd = openat(df, path, O_RDONLY | O_CLOEXEC), n = rd(fd, b, sizeof b); if (fd >= 0) close(fd);
	char *s = strrchr(b, '/'); s = s ? s + 1 : b;
	int arg = n > 0 && *s && !strpbrk(s, " :") && ((cl == 15 && strlen(s) > cl && !strncmp(s, comm, cl)) || comm[0] == '.');
	snprintf(out, 64, "%s", arg ? s : comm);
	char *w = strstr(out, "-wrapped");
	if (out[0] == '.' && w && w > out + 1) { *w = 0; memmove(out, out + 1, strlen(out)); }
}
// each /proc/<pid>/stat (and io, while shown) stays open and is pread every tick (open is the expensive part:
// a path walk per pid); a reused pid makes the old fd fail with ESRCH, so it's reopened
static void s_proc(void) {
	static DIR *d; if (!d && !(d = opendir("/proc"))) return;
	rewinddir(d); int df = procfd = dirfd(d); struct dirent *e;
	P *t = pp; pp = ps; ps = t; npp = np; np = 0;
	static int *kp, *kn, nkp, kcap; int nkn = 0, k0 = 0; // kernel thread pids seen last scan: skipped unread (a pid only returns after wrapping pid_max)
	if (pns != ns - 1) { for (int i = 0; i < npp; i++) pclose_(&pp[i]); npp = 0; } // stale previous: lifetime averages
	pns = ns;
	double life = upt * hz; int j0 = 0, det_seen = 0;
	while ((e = readdir(d))) {
		if (!isdigit((unsigned char)e->d_name[0])) continue;
		int pid = (int)dec(e->d_name), j = -1;
		while (k0 < nkp && kp[k0] < pid) k0++;
		if (nkn == kcap) kcap = kcap ? kcap * 2 : 512, kn = realloc(kn, kcap * sizeof *kn), kp = realloc(kp, kcap * sizeof *kp);
		if (k0 < nkp && kp[k0] == pid) { kn[nkn++] = pid; continue; }
		while (j0 < npp && pp[j0].pid < pid) pclose_(&pp[j0++]); // both pid-ascending: a merge, gone pids closed
		if (j0 < npp && pp[j0].pid == pid) j = j0++;
		char b[1024]; int fd = j >= 0 ? pp[j].fd : -1, iofd = j >= 0 ? pp[j].iofd : -1, cgfd = j >= 0 ? pp[j].cgfd : -1; ssize_t n = fd >= 0 ? pread(fd, b, sizeof b - 1, 0) : -1;
		if (n <= 0) { // new pid, or the old one was reused
			close3(fd, iofd, cgfd); iofd = cgfd = -1; j = -1;
			char path[32]; snprintf(path, sizeof path, "%s/stat", e->d_name);
			if ((fd = openat(df, path, O_RDONLY | O_CLOEXEC)) < 0 || (n = pread(fd, b, sizeof b - 1, 0)) <= 0) { if (fd >= 0) close(fd); continue; }
		}
		b[n] = 0;
		char *l = strchr(b, '('), *r = strrchr(b, ')'), *f[22]; int k = 0;
		if (!l || !r) { close3(fd, iofd, cgfd); continue; }
		for (char *s = r + 2; k < 22 && *s; k++) { f[k] = s; while (*s && *s != ' ') s++; s += !!*s; } // field starts: after ") ", then after each space
		if (k < 22 || dec(f[6]) & 0x00200000) { close3(fd, iofd, cgfd); if (k >= 22) kn[nkn++] = pid; continue; } // PF_KTHREAD: hidden
		if (np == pcap) { pcap = pcap ? pcap * 2 : 1024; ps = realloc(ps, pcap * sizeof *ps); pp = realloc(pp, pcap * sizeof *pp); }
		P *p = &ps[np++];
		p->pid = pid; p->fd = fd; p->iofd = iofd; p->cgfd = cgfd; p->ppid = (int)dec(f[1]); p->st = *f[0];
		char comm[16]; int nl = MIN((int)(r - l - 1), 15); memcpy(comm, l + 1, nl); comm[nl] = 0;
		p->ticks = dec(f[11]) + dec(f[12]); p->thr = (int)dec(f[17]);
		p->start = dec(f[19]); p->rss = dec(f[21]) * pagesz;
		int same = j >= 0 && pp[j].start == p->start;
		struct stat st; p->uid = same ? pp[j].uid : !fstat(fd, &st) ? (int)st.st_uid : -1; // /proc/<pid> files belong to its user
		p->cg = cgmode ? cg_of(p, same ? &pp[j] : 0) : -1;
		if (same && !strcmp(pp[j].comm, comm)) memcpy(p->name, pp[j].name, sizeof p->name); else proc_name(df, e->d_name, comm, p->name);
		memcpy(p->comm, comm, sizeof comm);
		if (same && dtot) p->cpu = (p->ticks - MIN(p->ticks, pp[j].ticks)) * 100.0f / dtot;
		else p->cpu = life > p->start ? p->ticks * 100.0f / (float)(life - p->start) / ncpu : 0; // first sight: lifetime average
		p->ior = p->iow = p->rr = p->wr = p->nr = p->nt = 0;
		if (io_on || (det && pid == det_pid)) { // disk bytes; other users' processes are unreadable without root (-2: don't retry)
			if (p->iofd == -1) { char path[32]; snprintf(path, sizeof path, "%s/io", e->d_name); p->iofd = openat(df, path, O_RDONLY | O_CLOEXEC); if (p->iofd < 0) p->iofd = -2; }
			char io[512]; char *q;
			if (p->iofd >= 0 && rd(p->iofd, io, sizeof io) && (q = strstr(io, "read_bytes: "))) {
				p->ior = dec(q += 12); while ((unsigned)(*q - '0') < 10) q++;
				q = !strncmp(q, "\nwrite_bytes: ", 14) ? q + 1 : strstr(q, "write_bytes: "); p->iow = q ? dec(q + 13) : 0; // the next line, as the kernel prints it
				if (same && dt > 0 && pp[j].ior) { p->rr = (u64)((p->ior - MIN(p->ior, pp[j].ior)) / dt); p->wr = (u64)((p->iow - MIN(p->iow, pp[j].iow)) / dt); }
			}
		}
		if (det && pid == det_pid) det_seen = 1;
	}
	while (j0 < npp) pclose_(&pp[j0++]);
	int *kt = kp; kp = kn; kn = kt; nkp = nkn;
	if (det && det_pid > 0 && !det_seen) det = 0; // the process exited
}
// per-process network: tcp byte counters of every socket (sock_diag, no root), loopback skipped; owners found through
// /proc/<pid>/fd (own processes only) when an unknown socket moves data, then cached. udp (quic) has no counters
typedef struct { unsigned ino; int pid; u64 rx, tx, drx, dtx; } Sk; // pid: -1 unknown, 0 not ours
static Sk *sk, *skp; // current, previous (inode-ascending)
static int nsk, nskp, skcap, skpcap, fd_diag = -1, sk_ns = -2;
static int find(int pid);
static int skcmp(const void *a, const void *b) { unsigned x = ((const Sk *)a)->ino, y = ((const Sk *)b)->ino; return (x > y) - (x < y); }
static int loopback(int fam, const void *addr) {
	const uint8_t *b = addr; static const uint8_t one[16] = {[15] = 1}, v4[12] = {[10] = 0xff, [11] = 0xff};
	return fam == AF_INET ? b[0] == 127 : !memcmp(b, one, 16) || (!memcmp(b, v4, 12) && b[12] == 127);
}
// states 1-5, 8, 9, 11 (established through closing): the ones that move data. listen, time-wait and close carry no
// counters to speak of, and 13 (bound-inactive) walks the whole bind hash: as much kernel time again as the dump itself.
// the old TCPDIAG_GETSOCK request dumps v4 and v6 (AF_UNSPEC) in one walk of the shared hash; SOCK_DIAG_BY_FAMILY takes two
static void sk_dump(void) {
	struct { struct nlmsghdr nh; struct inet_diag_req r; } q = {{sizeof q, TCPDIAG_GETSOCK, NLM_F_REQUEST | NLM_F_DUMP, 0, 0},
		{.idiag_family = AF_UNSPEC, .idiag_ext = 1 << (INET_DIAG_INFO - 1), .idiag_states = 0xb3e}};
	if (send(fd_diag, &q, sizeof q, 0) < 0) return;
	static char b[1 << 16];
	for (;;) {
		int n = (int)recv(fd_diag, b, sizeof b, 0); if (n <= 0) return;
		for (int o = 0; o + (int)sizeof(struct nlmsghdr) <= n;) {
			struct nlmsghdr *h = (void *)(b + o); int hl = (int)h->nlmsg_len;
			if (hl < (int)sizeof *h || o + hl > n || h->nlmsg_type == NLMSG_DONE || h->nlmsg_type == NLMSG_ERROR) return;
			o += (hl + 3) & ~3;
			struct inet_diag_msg *m = (void *)((char *)h + NLMSG_HDRLEN);
			if (hl < (int)(NLMSG_HDRLEN + sizeof *m) || !m->idiag_inode || loopback(m->idiag_family, m->id.idiag_src)) continue;
			for (char *ap = (char *)(m + 1), *ae = (char *)h + hl; ap + sizeof(struct rtattr) <= ae;) {
				struct rtattr *a = (void *)ap; int al = a->rta_len; if (al < (int)sizeof *a || ap + al > ae) break;
				size_t pl = al - sizeof *a;
				if (a->rta_type == INET_DIAG_INFO && pl >= offsetof(struct tcp_info, tcpi_bytes_received) + 8) {
					struct tcp_info ti; memset(&ti, 0, sizeof ti); memcpy(&ti, ap + sizeof *a, MIN(pl, sizeof ti));
					if (nsk == skcap) skcap = skcap ? skcap * 2 : 256, sk = realloc(sk, skcap * sizeof *sk);
					sk[nsk++] = (Sk){m->idiag_inode, -1, ti.tcpi_bytes_received, ti.tcpi_bytes_acked, 0, 0};
				}
				ap += (al + 3) & ~3;
			}
		}
	}
}
static void sk_owners(void) { // inode → pid from every readable /proc/<pid>/fd: raw getdents, no DIR (its fstat, fcntl, malloc)
	for (int i = 0; i < nsk; i++) if (sk[i].pid < 0) sk[i].pid = 0;
	char path[32], l[64]; static char db[1 << 14];
	for (int i = 0; i < np; i++) {
		snprintf(path, sizeof path, "%d/fd", ps[i].pid);
		int dfd = openat(procfd, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC); if (dfd < 0) continue;
		for (ssize_t dn; (dn = getdents64(dfd, db, sizeof db)) > 0;)
			for (ssize_t o = 0; o < dn;) {
				struct dirent64 *e = (void *)(db + o); o += e->d_reclen;
				if (e->d_name[0] == '.') continue; // . and ..: not links
				ssize_t n = readlinkat(dfd, e->d_name, l, sizeof l - 1); if (n < 9 || memcmp(l, "socket:[", 8)) continue;
				l[n] = 0; Sk key = {.ino = (unsigned)strtoul(l + 8, 0, 10)}, *s = bsearch(&key, sk, nsk, sizeof *sk, skcmp);
				if (s && !s->pid) s->pid = ps[i].pid;
			}
		close(dfd);
	}
}
static void s_pnet(void) {
	if (fd_diag == -1 && (fd_diag = socket(AF_NETLINK, SOCK_DGRAM | SOCK_CLOEXEC, NETLINK_SOCK_DIAG)) < 0) fd_diag = -2;
	if (fd_diag < 0) return;
	Sk *t = skp; skp = sk; sk = t; int c = skpcap; skpcap = skcap; skcap = c; nskp = nsk; nsk = 0;
	int fresh = sk_ns != ns - 1, need = 0; sk_ns = ns; // fresh: previous counters stale, this tick is the baseline
	sk_dump(); if (nsk) qsort(sk, nsk, sizeof *sk, skcmp); // no sockets yet: sk is still null
	for (int i = 0, j = 0; i < nsk; i++) {
		Sk *s = &sk[i]; while (j < nskp && skp[j].ino < s->ino) j++;
		s->drx = s->rx; s->dtx = s->tx; // new socket: everything it moved is new
		if (j < nskp && skp[j].ino == s->ino) { s->pid = skp[j].pid; s->drx -= MIN(s->rx, skp[j].rx); s->dtx -= MIN(s->tx, skp[j].tx); }
		if (fresh) s->drx = s->dtx = 0;
		if ((s->drx || s->dtx) && s->pid < 0) need = 1;
	}
	if (need) sk_owners();
	for (int i = 0; dt > 0 && i < nsk; i++) {
		Sk *s = &sk[i]; int k = s->pid > 0 && (s->drx || s->dtx) ? find(s->pid) : -1; if (k < 0) continue;
		ps[k].nr += (u64)(s->drx / dt); ps[k].nt += (u64)(s->dtx / dt);
	}
}

// cgroups (cgroup tree): every cgroup v2 directory holding a process, and its ancestors; the kernel's accounting of each
// (cpu.stat, memory.*, io.stat, pids.*, *.pressure, all of it covering descendants), read through descriptors kept
// open; rates and min/max since the cgroup was first seen
enum { CF_CPU, CF_CMAX, CF_MEM, CF_MMAX, CF_PEAK, CF_SWAP, CF_MSTAT, CF_MEV, CF_PIDS, CF_PMAX, CF_IO, CF_PCPU, CF_PMEM, CF_PIO, CF_SMAX, NCF };
static const char *const cgfile[NCF] = {"cpu.stat", "cpu.max", "memory.current", "memory.max", "memory.peak", "memory.swap.current",
	"memory.stat", "memory.events", "pids.current", "pids.max", "io.stat", "cpu.pressure", "memory.pressure", "io.pressure", "memory.swap.max"};
typedef struct {
	char path[256], label[96], user[64]; // path under /sys/fs/cgroup ("/" the root); label: shown name; user: its processes' (name, uid)
	int id, fd[NCF], par, kid, sib, keep, seen, nproc, pid0, uid, puid, n; // id: stable key (rows: -id); pid0: a process of its own, puid its user; n: samples
	u64 usage, thr_us, mem, mem_lo, mem_hi, mem_max, peak, swap, anon, file, kern, ev_high, ev_max, ev_oom, ev_kill, pids, pids_hi, pids_max, start; // start: its oldest process's, in jiffies since boot
	u64 rb, wb, rr, wr, io_hi, rx, tx, nr, nt, net_hi, netns, q_used, q_lim, qi_used, qi_lim, swap_max; // qi: the quota's inodes; rx/tx: its own network namespace's, else 0; q: disk quota
	float cpu, cpu_lo, cpu_hi, thr, thr_hi, cores, psi[3], psi_hi[3]; // cpu: % of the machine; thr: % of the tick throttled; cores: cpu.max
} CG;
static CG *cg;
static int ncg, cgcap, cg_ids;
static u64 host_netns;
static int cg_find(int key) { for (int c = 0; c < ncg; c++) if (cg[c].path[0] && -cg[c].id == key) return c; return -1; } // key: -id
static int cg_get(const char *path) { // find or add, with its ancestors
	int fr = -1;
	for (int c = 0; c < ncg; c++) { if (!cg[c].path[0]) { if (fr < 0) fr = c; } else if (!strcmp(cg[c].path, path)) return c; }
	int par = -1;
	if (strcmp(path, "/")) { char pa[256]; snprintf(pa, sizeof pa, "%s", path); char *s = strrchr(pa, '/'); if (s == pa) s[1] = 0; else if (s) *s = 0; par = cg_get(pa); }
	if (fr < 0) { for (fr = 0; fr < ncg && cg[fr].path[0]; fr++) {} } // the parent may have taken the free slot
	if (fr == ncg) { if (ncg == cgcap) cgcap = cgcap ? cgcap * 2 : 64, cg = realloc(cg, cgcap * sizeof *cg); ncg++; }
	CG *g = &cg[fr]; memset(g, 0, sizeof *g); snprintf(g->path, sizeof g->path, "%s", path);
	for (int k = 0; k < NCF; k++) g->fd[k] = -1;
	g->id = ++cg_ids; g->par = par; g->uid = -1; g->mem_lo = ~0ull; g->cpu_lo = 1e9f;
	const char *b = strrchr(path, '/'); snprintf(g->label, sizeof g->label, "%s", b && b[1] ? b + 1 : "/");
	return fr;
}
static void cg_free(int c) { for (int k = 0; k < NCF; k++) if (cg[c].fd[k] >= 0) close(cg[c].fd[k]); cg[c].path[0] = 0; }
static int cg_of(P *p, const P *prev) {
	if (p->cgfd == -1) { char path[40]; snprintf(path, sizeof path, "/proc/%d/cgroup", p->pid); p->cgfd = openr(path); if (p->cgfd < 0) p->cgfd = -2; }
	char b[512]; if (p->cgfd < 0 || !rd(p->cgfd, b, sizeof b)) return -1;
	char *s = strstr(b, "0::"); if (!s) return -1; // v2 only
	s += 3; char *e = strchr(s, '\n'); if (e) *e = 0;
	if (prev && prev->cg >= 0 && prev->cg < ncg && !strcmp(cg[prev->cg].path, s)) return prev->cg; // unmoved
	return cg_get(s);
}
static int cgr(CG *g, int k, char *b, int n) { // reads one of its files (-2: absent, not retried)
	if (g->fd[k] == -1) { char p[320]; snprintf(p, sizeof p, "/sys/fs/cgroup%s%s%s", g->path, strcmp(g->path, "/") ? "/" : "", cgfile[k]); g->fd[k] = openr(p); if (g->fd[k] < 0) g->fd[k] = -2; }
	return g->fd[k] >= 0 ? rd(g->fd[k], b, n) : 0;
}
static u64 kv(const char *b, const char *k) { // "key value" lines
	size_t l = strlen(k);
	for (const char *p = b; p && *p; p = strchr(p, '\n'), p = p ? p + 1 : 0) if (!strncmp(p, k, l) && p[l] == ' ') return strtoull(p + l + 1, 0, 10);
	return 0;
}
static u64 cg_num(CG *g, int k) { char b[32]; return cgr(g, k, b, sizeof b) ? strtoull(b, 0, 10) : 0; } // "max": 0
static void cg_user(CG *g) { // its processes' user: systemd's userdb gives instances and containers their names, the real name first
	struct passwd *pw = g->uid >= 0 ? getpwuid(g->uid) : 0;
	const char *b = strrchr(g->path, '/'), *base = b && b[1] ? b + 1 : "/";
	if (pw) snprintf(g->user, sizeof g->user, "%s (%d)", pw->pw_name, g->uid); else if (g->uid >= 0) snprintf(g->user, sizeof g->user, "%d", g->uid); else g->user[0] = 0;
	if (pw && pw->pw_gecos && *pw->pw_gecos && g->uid) snprintf(g->label, sizeof g->label, "%s · %s", pw->pw_gecos, base);
	else if (pw && g->uid && strcmp(pw->pw_name, base)) snprintf(g->label, sizeof g->label, "%s · %s", base, pw->pw_name);
	else snprintf(g->label, sizeof g->label, "%s", base);
}
static void cg_read(CG *g) {
	static char b[8192]; char *q; int first = !g->n;
	if (cgr(g, CF_CPU, b, sizeof b)) { // usage, throttling (µs)
		u64 us = kv(b, "usage_usec"), tu = kv(b, "throttled_usec");
		if (!first && dt > 0) {
			g->cpu = (us - MIN(us, g->usage)) / (dt * 1e4 * ncpu); g->thr = MIN((tu - MIN(tu, g->thr_us)) / (dt * 1e4), 100);
			g->cpu_lo = MIN(g->cpu_lo, g->cpu); g->cpu_hi = MAX(g->cpu_hi, g->cpu); g->thr_hi = MAX(g->thr_hi, g->thr);
		}
		g->usage = us; g->thr_us = tu;
	}
	g->cores = 0; if (cgr(g, CF_CMAX, b, sizeof b) && isdigit((unsigned char)b[0])) { char *e; double qu = strtod(b, &e), pe = strtod(e, 0); g->cores = pe > 0 ? qu / pe : 0; }
	g->mem = cg_num(g, CF_MEM); g->mem_max = cg_num(g, CF_MMAX); g->peak = cg_num(g, CF_PEAK); g->swap = cg_num(g, CF_SWAP); g->swap_max = cg_num(g, CF_SMAX);
	if (g->fd[CF_MEM] >= 0) g->mem_lo = MIN(g->mem_lo, g->mem), g->mem_hi = MAX(g->mem_hi, g->mem);
	if (cgr(g, CF_MSTAT, b, sizeof b)) g->anon = kv(b, "anon"), g->file = kv(b, "file"), g->kern = kv(b, "kernel");
	if (cgr(g, CF_MEV, b, sizeof b)) g->ev_high = kv(b, "high"), g->ev_max = kv(b, "max"), g->ev_oom = kv(b, "oom"), g->ev_kill = kv(b, "oom_kill");
	g->pids = cg_num(g, CF_PIDS); g->pids_max = cg_num(g, CF_PMAX); g->pids_hi = MAX(g->pids_hi, g->pids);
	if (cgr(g, CF_IO, b, sizeof b)) { // every device's bytes
		u64 r = 0, w = 0;
		for (q = b; (q = strstr(q, "rbytes=")); q += 7) r += strtoull(q + 7, 0, 10);
		for (q = b; (q = strstr(q, "wbytes=")); q += 7) w += strtoull(q + 7, 0, 10);
		if (!first && dt > 0) g->rr = (u64)((r - MIN(r, g->rb)) / dt), g->wr = (u64)((w - MIN(w, g->wb)) / dt), g->io_hi = MAX(g->io_hi, g->rr + g->wr);
		g->rb = r; g->wb = w;
	}
	for (int k = 0; k < 3; k++) { // pressure: share of the last 10 s some task waited on cpu / memory / io
		g->psi[k] = cgr(g, CF_PCPU + k, b, sizeof b) && (q = strstr(b, "some avg10=")) ? strtof(q + 11, 0) : 0;
		g->psi_hi[k] = MAX(g->psi_hi[k], g->psi[k]);
	}
	g->nr = g->nt = 0; // net: its processes' own network namespace (one that isn't the host's): the namespace's interfaces, loopback skipped
	struct stat st; char path[48];
	snprintf(path, sizeof path, "/proc/%d/net/dev", g->pid0);
	if (g->pid0 && !stat(path, &st) && (u64)st.st_ino != host_netns) {
		int fd = openr(path); rdall(fd, b, sizeof b); if (fd >= 0) close(fd);
		u64 rx = 0, tx = 0; char *p = strchr(b, '\n'); p = p ? strchr(p + 1, '\n') : 0;
		while (p && *++p) {
			char *c = strchr(p, ':'); if (!c) break;
			char *s = p; while (*s == ' ') s++;
			c++; u64 f[9]; for (int k = 0; k < 9; k++) f[k] = strtoull(c, &c, 10);
			if (strncmp(s, "lo:", 3)) rx += f[0], tx += f[8];
			p = strchr(c, '\n');
		}
		if (g->netns == (u64)st.st_ino && dt > 0) g->nr = (u64)((rx - MIN(rx, g->rx)) / dt), g->nt = (u64)((tx - MIN(tx, g->tx)) / dt), g->net_hi = MAX(g->net_hi, g->nr + g->nt);
		g->rx = rx; g->tx = tx; g->netns = st.st_ino;
	} else g->netns = 0;
	g->q_lim = g->q_used = g->qi_lim = g->qi_used = 0; // disk: its user's quota on its processes' filesystem (root only)
	snprintf(path, sizeof path, "/proc/%d/cwd", g->pid0);
	int fd = g->pid0 && g->uid > 0 ? open(path, O_PATH | O_DIRECTORY | O_CLOEXEC) : -1; // O_PATH: a user's fuse or dead network cwd can't hang it
	if (fd >= 0) {
#ifdef SYS_quotactl_fd
		struct dqblk d; if (!syscall(SYS_quotactl_fd, fd, QCMD(Q_GETQUOTA, USRQUOTA), g->uid, &d)) g->q_used = d.dqb_curspace, g->q_lim = d.dqb_bhardlimit * 1024, g->qi_used = d.dqb_curinodes, g->qi_lim = d.dqb_ihardlimit;
#endif
		close(fd);
	}
	g->n++;
}
static void s_cg(void) {
	for (int c = 0; c < ncg; c++) cg[c].seen = cg[c].nproc = cg[c].pid0 = 0, cg[c].puid = -1, cg[c].start = ~0ull;
	for (int i = 0; i < np; i++) { // a process of its own (preferably another user's than root) and every cgroup up to the root stay
		int c = ps[i].cg; if (c < 0) continue;
		CG *g = &cg[c]; g->nproc++;
		for (int a = c; a >= 0; a = cg[a].par) cg[a].start = MIN(cg[a].start, ps[i].start);
		if (!g->pid0 || (ps[i].uid > 0 && g->puid <= 0)) g->pid0 = ps[i].pid, g->puid = ps[i].uid;
		for (int a = c; a >= 0 && !cg[a].seen; a = cg[a].par) cg[a].seen = 1;
	}
	for (int c = 0; c < ncg; c++) if (cg[c].path[0] && !cg[c].seen) cg_free(c);
	for (int c = 0; c < ncg; c++) {
		CG *g = &cg[c]; if (!g->path[0]) continue;
		if (g->nproc && (g->puid != g->uid || !(g->n % 60))) g->uid = g->puid, cg_user(g); // names: looked up again each minute
		cg_read(g);
	}
	if (det && det_pid < 0 && cg_find(det_pid) < 0) det = 0; // the cgroup went away
}
static void cg_reset(void) { if (det_pid < 0) det = 0; for (int c = 0; c < ncg; c++) if (cg[c].path[0]) cg_free(c); ncg = 0; for (int i = 0; i < np; i++) ps[i].cg = -1; }

static void sample(void) {
	double t = clk(CLOCK_MONOTONIC); dt = ns ? t - last_t : 0; last_t = t;
	s_cpu(); s_mem(); s_disks(); s_net(); if (gpu) s_gpu(); if (proc_on) { s_proc(); if (cgmode) s_cg(); if (net_on || det) s_pnet(); det_record(0); }
	ns++;
}

// ── process list view ───────────────────────────────────────────────────────────────────────────────
enum { K_NAME, K_THR, K_TIME, K_IO, K_NET, K_MEM, K_CPU, NK };
static int skey = K_CPU, srev, tree, sel = -1, off, sel_pid, filtering, prompt;
static const struct { int n; const char *name; } sigs[] = {{SIGHUP, "HUP"}, {SIGINT, "INT"}, {SIGQUIT, "QUIT"}, {SIGKILL, "KILL"},
	{SIGUSR1, "USR1"}, {SIGUSR2, "USR2"}, {SIGTERM, "TERM"}, {SIGCONT, "CONT"}, {SIGSTOP, "STOP"}, {SIGTSTP, "TSTP"}};
#define NSIG_M (int)(sizeof sigs / sizeof *sigs)
static int sigmenu, sig_i = 6; // default TERM
static char filt[64];
static int *dl, *dmask, *ddep, ndl, dcap; // displayed rows: proc index (cgroup c: -2-c), last-child mask, depth
static int cmp(const void *a, const void *b) {
	const P *x = &ps[*(const int *)a], *y = &ps[*(const int *)b]; int c = 0;
	switch (skey) {
	case K_NAME: c = -strcasecmp(x->name, y->name); break;
	case K_THR: c = (x->thr > y->thr) - (x->thr < y->thr); break;
	case K_TIME: c = (x->ticks > y->ticks) - (x->ticks < y->ticks); break;
	case K_IO: c = (x->rr + x->wr > y->rr + y->wr) - (x->rr + x->wr < y->rr + y->wr); break;
	case K_NET: c = (x->nr + x->nt > y->nr + y->nt) - (x->nr + x->nt < y->nr + y->nt); break;
	case K_MEM: c = (x->rss > y->rss) - (x->rss < y->rss); break;
	case K_CPU: c = (x->cpu > y->cpu) - (x->cpu < y->cpu); break;
	}
	if (srev) c = -c;
	return c ? -c : x->pid - y->pid;
}
static int zero_key(const P *p) {
	switch (skey) {
	case K_TIME: return !p->ticks;
	case K_IO: return !(p->rr + p->wr);
	case K_NET: return !(p->nr + p->nt);
	case K_MEM: return !p->rss;
	case K_CPU: return p->cpu == 0;
	default: return 0; // name, threads: everything sorted
	}
}
static int cgcmp(const void *a, const void *b) { // the same columns: Thr is pids, Time its cpu time
	const CG *x = &cg[*(const int *)a], *y = &cg[*(const int *)b]; int c = 0;
	switch (skey) {
	case K_NAME: c = -strcasecmp(x->label, y->label); break;
	case K_THR: c = (x->pids > y->pids) - (x->pids < y->pids); break;
	case K_TIME: c = (x->usage > y->usage) - (x->usage < y->usage); break;
	case K_IO: c = (x->rr + x->wr > y->rr + y->wr) - (x->rr + x->wr < y->rr + y->wr); break;
	case K_NET: c = (x->nr + x->nt > y->nr + y->nt) - (x->nr + x->nt < y->nr + y->nt); break;
	case K_MEM: c = (x->mem > y->mem) - (x->mem < y->mem); break;
	case K_CPU: c = (x->cpu > y->cpu) - (x->cpu < y->cpu); break;
	}
	if (srev) c = -c;
	return c ? -c : x->id - y->id;
}
// a row is a process index, or a cgroup's -2-index; -1: none
#define CGE(c) (-2 - (c))
static int rkey(int e) { return e >= 0 ? ps[e].pid : -cg[-2 - e].id; } // what selection and details follow: pid, or a cgroup's -id
static int rsib(int e) { return e >= 0 ? ps[e].sib : cg[-2 - e].sib; }
static int rkid(int e) { return e >= 0 ? ps[e].kid : cg[-2 - e].kid; }
static int rkeep(int e) { return e >= 0 ? ps[e].keep : cg[-2 - e].keep; }
static void rset(int e, int kid, int v) { int *f = e >= 0 ? (kid ? &ps[e].kid : &ps[e].sib) : (kid ? &cg[-2 - e].kid : &cg[-2 - e].sib); *f = v; }
static void row(int i, int dep, int mask) { dl[ndl] = i; ddep[ndl] = dep; dmask[ndl++] = mask; }
static int last(int k, int l) { return l < 32 && dmask[k] >> l & 1; } // row k: its ancestor at depth l is a last child (not kept past 31)
static void dfs(int e, int dep, int mask) {
	row(e, dep, mask);
	for (int c = rkid(e); c != -1;) {
		int n = rsib(c); while (n != -1 && !rkeep(n)) n = rsib(n);
		if (rkeep(c)) dfs(c, dep + 1, mask | (n == -1 && dep < 31 ? (int)(1u << (dep + 1)) : 0));
		c = n;
	}
}
static int find(int pid) {
	int lo = 0, hi = np - 1;
	while (lo <= hi) { int m = (lo + hi) / 2; if (ps[m].pid < pid) lo = m + 1; else if (ps[m].pid > pid) hi = m - 1; else return m; }
	return -1;
}
static void build(void) {
	if (dcap < np + ncg) { dcap = pcap + cgcap; dl = realloc(dl, dcap * sizeof *dl); dmask = realloc(dmask, dcap * sizeof *dmask); ddep = realloc(ddep, dcap * sizeof *ddep); }
	static int *ix, *zx, icap; if (icap < np) { icap = pcap; ix = realloc(ix, icap * sizeof *ix); zx = realloc(zx, icap * sizeof *zx); }
	int nx = 0, nz = 0; // most processes have a zero key (idle: no cpu, io, net this tick); among themselves they're already
	for (int i = 0; i < np; i++) { // in order (pid), so only the rest is sorted, then the two lists merged
		if (zero_key(&ps[i])) zx[nz++] = i; else ix[nx++] = i;
		ps[i].keep = !filt[0] || strcasestr(ps[i].name, filt); ps[i].kid = ps[i].sib = -1;
	}
	if (nx) qsort(ix, nx, sizeof *ix, cmp); // np 0 (proc box never shown): ix is still null
	for (int i = nx - 1, j = nz - 1, k = np - 1; j >= 0; k--) ix[k] = i >= 0 && cmp(&ix[i], &zx[j]) > 0 ? ix[i--] : zx[j--]; // from the back
	ndl = 0;
	int cgt = tree == 2; // cgroup tree: cgroups, under each its child cgroups, then its processes as trees of their own
	if (!tree) { for (int i = 0; i < np; i++) if (ps[ix[i]].keep) row(ix[i], 0, 0); }
	else {
		static int *par, *tail, tcap; if (tcap < np) { tcap = pcap; par = realloc(par, tcap * sizeof *par); tail = realloc(tail, tcap * sizeof *tail); }
		for (int i = 0; i < np; i++) {
			par[i] = ps[i].ppid ? find(ps[i].ppid) : -1; tail[i] = -1;
			if (cgt && par[i] >= 0 && ps[par[i]].cg != ps[i].cg) par[i] = -1;
		}
		for (int c = 0; cgt && c < ncg; c++) cg[c].keep = cg[c].path[0] && (!filt[0] || strcasestr(cg[c].label, filt)), cg[c].kid = cg[c].sib = -1;
		if (filt[0]) for (int i = 0; i < np; i++) if (ps[i].keep) {
			for (int a = par[i]; a >= 0 && !ps[a].keep; a = par[a]) ps[a].keep = 2;
			for (int c = cgt ? ps[i].cg : -1; c >= 0 && !cg[c].keep; c = cg[c].par) cg[c].keep = 2;
		}
		for (int c = 0; cgt && filt[0] && c < ncg; c++) if (cg[c].keep == 1) for (int a = cg[c].par; a >= 0 && !cg[a].keep; a = cg[a].par) cg[a].keep = 2;
		for (int k = 0; k < np; k++) { // children in sorted order
			int i = ix[k], a = par[i]; if (a < 0) continue;
			if (tail[a] < 0) ps[a].kid = i; else ps[tail[a]].sib = i;
			tail[a] = i;
		}
		if (cgt) {
			static int *cx, *ct, ccap; if (ccap < ncg) { ccap = cgcap; cx = realloc(cx, ccap * sizeof *cx); ct = realloc(ct, ccap * sizeof *ct); }
			int n = 0; for (int c = 0; c < ncg; c++) { ct[c] = -1; if (cg[c].path[0]) cx[n++] = c; }
			if (n) qsort(cx, n, sizeof *cx, cgcmp);
			#define ADD(c, e) do { if (ct[c] == -1) cg[c].kid = (e); else rset(ct[c], 0, (e)); ct[c] = (e); } while (0)
			for (int k = 0; k < n; k++) if (cg[cx[k]].par >= 0) ADD(cg[cx[k]].par, CGE(cx[k]));
			for (int k = 0; k < np; k++) { int i = ix[k]; if (par[i] < 0 && ps[i].cg >= 0) ADD(ps[i].cg, i); }
			#undef ADD
			for (int k = 0; k < n; k++) if (cg[cx[k]].par < 0 && cg[cx[k]].keep) dfs(CGE(cx[k]), 0, 0);
			for (int k = 0; k < np; k++) if (par[ix[k]] < 0 && ps[ix[k]].cg < 0 && ps[ix[k]].keep) dfs(ix[k], 0, 0); // cgroup unreadable
		} else for (int k = 0; k < np; k++) if (par[ix[k]] < 0 && ps[ix[k]].keep) dfs(ix[k], 0, 0);
	}
	if (sel >= 0) { // keep the cursor row; only an opened (Enter) row or a signal's target follows across re-sorts
		int j = -1; for (int k = 0; k < ndl; k++) if ((det || prompt || sigmenu) && rkey(dl[k]) == sel_pid) { j = k; break; }
		if (j < 0) prompt = sigmenu = 0; // the target left the list: never offer the row's next process
		sel = j >= 0 ? j : MIN(sel, ndl - 1);
		if (sel >= 0) sel_pid = rkey(dl[sel]);
	}
}

// ── layout ──────────────────────────────────────────────────────────────────────────────────────────
enum { B_CPU, B_MEM, B_NET, B_PROC, B_GPU, NB };
typedef struct { int x, y, w, h; } Rect;
static Rect R[NB];
static unsigned conf = 0xf, shown, avail = 0xf; // gpu starts hidden: 5 shows it
static int prio = -1, small, need_w, need_h;
#define HAS(s, b) ((s) >> (b) & 1)
static void bottom_min(unsigned s, int *w, int *h) {
	int m = HAS(s, B_MEM), n = HAS(s, B_NET), lw = m || n ? 26 : 0, lh = (m ? 7 : 0) + (n ? 5 : 0);
	if (HAS(s, B_PROC)) *w = lw + 30, *h = MAX(12, lh);
	else if (m && n && W >= 52) *w = 52, *h = 7;
	else *w = lw, *h = lh;
}
static int fits(unsigned s) {
	int w, h; bottom_min(s, &w, &h);
	if (HAS(s, B_CPU)) w = MAX(w, 34), h += 6;
	if (HAS(s, B_GPU)) w = MAX(w, 34), h += 5;
	need_w = w; need_h = h; return W >= w && H >= h;
}
static int core_cell(void) { int d = 1; for (int n = ncpu - 1; n >= 10; n /= 10) d++; return 1 + d + 1 + 3 + 1 + 4; } // C12 ▁▂▃ 100%
static int core_rows(int w) { int cols = MAX(1, MIN(ncpu, (w + 1) / (core_cell() + 1))); return (ncpu + cols - 1) / cols; }
static int mem_rows(void) { return 1 + !!sw_tot + psi_on(); } // avail, swap with its io, pressure
static int side_rows(void) { int nm = mem_rows(), r = nm; while (MIN(nd, r / 2) + MAX(0, (r - nm) / 2) < nd) r++; return r; } // disks two rows each, right column then under mem
static void layout(void) {
	unsigned s = conf & avail;
	int order[4] = {B_PROC, B_NET, B_GPU, B_MEM}, k = 0, o[5];
	for (int i = 0; i < 4; i++) if (order[i] != prio) o[k++] = order[i];
	if (prio >= 0 && prio != B_CPU) o[k++] = prio;
	for (int i = 0; i < k && !fits(s); i++) if (s & ~(1u << o[i])) s &= ~(1u << o[i]);
	small = s && !fits(s); shown = small ? 0 : s; proc_on = HAS(shown, B_PROC); if (!proc_on) prompt = sigmenu = 0;
	if (!shown) return;
	unsigned b = shown & (1 << B_MEM | 1 << B_NET | 1 << B_PROC);
	int bw, bh, ch = 0, gh = 0; bottom_min(shown, &bw, &bh);
	int cn = 2 + 1 + core_rows(W - 2) + 1 + 8, gn = 12; // natural heights: stats above an 8/6-row graph
	if (HAS(shown, B_CPU)) ch = b ? MAX(6, MIN(H / 3, cn)) : HAS(shown, B_GPU) ? H - MAX(5, MIN(H / 3, gn)) : H;
	if (HAS(shown, B_GPU)) gh = b ? MAX(5, MIN(H / 4, gn)) : H - ch;
	if (b) for (int d = bh - (H - ch - gh); d > 0; d--) { if (gh > 5) gh--; else if (ch > 6) ch--; }
	R[B_CPU] = (Rect){1, 1, W, ch}; R[B_GPU] = (Rect){1, 1 + ch, W, gh};
	int y = 1 + ch + gh, h = H - y + 1, m = HAS(b, B_MEM), n = HAS(b, B_NET);
	int mn = 2 + side_rows(), x = 1, lw = W;
	if (HAS(b, B_PROC)) {
		if (m || n) lw = MAX(26, MIN(W * 45 / 100, W - 30));
		R[B_PROC] = (Rect){m || n ? lw + 1 : 1, y, m || n ? W - lw : W, h};
	}
	if (m && n && !HAS(b, B_PROC) && W >= 52) { R[B_MEM] = (Rect){1, y, W / 2, h}; R[B_NET] = (Rect){1 + W / 2, y, W - W / 2, h}; return; }
	if (lw < 50) mn = 2 + mem_rows() + (nd ? 1 + 2 * nd : 0); // narrow mem stacks its disks below
	int mh = m && n ? MAX(MIN(mn, 7), MIN(mn, h - 5)) : h;
	if (m) R[B_MEM] = (Rect){x, y, lw, mh};
	if (n) R[B_NET] = (Rect){x, m ? y + mh : y, lw, m ? h - mh : h};
}

// ── drawing ─────────────────────────────────────────────────────────────────────────────────────────
static void hl(int n) { for (int i = 0; i < n; i++) put("─"); }
static void box(Rect r) { // no titles
	fg(N3); mv(r.y, r.x); put("┌"); hl(r.w - 2); put("┐");
	for (int y = r.y + 1; y < r.y + r.h - 1; y++) { mv(y, r.x); put("│"); mv(y, r.x + r.w - 1); put("│"); }
	mv(r.y + r.h - 1, r.x); put("└"); hl(r.w - 2); put("┘");
}
static void vsep(Rect r, int x) { fg(N3); mv(r.y, x); put("┬"); for (int y = r.y + 1; y < r.y + r.h - 1; y++) { mv(y, x); put("│"); } mv(r.y + r.h - 1, x); put("┴"); }
static void hsep(Rect r, int y) { fg(N3); mv(y, r.x); put("├"); hl(r.w - 2); put("┤"); }
static int temp_f(int c) { return c * 9 / 5 + 32; }
// border label ending at *xe (moves *xe left past it), only if it stays right of xmin
static int blabel(int y, int *xe, int xmin, const char *s, uint32_t c) {
	int n = cells(s); if (*xe - n < xmin) return 0;
	fg(c); text(y, *xe - n + 1, n, s); *xe -= n + 1; return 1;
}
static void ring(uint8_t *v, const uint8_t *r, int w) { for (int i = 0; i < w; i++) { int a = w - 1 - i; v[i] = a < ns ? r[(ns - 1 - a) & HM] : 0; } }
// the last w of n samples in ring hs, scaled to their peak (pk: floor; 100 for percent), oldest first
static void scale(uint8_t *v, int w, const u64 *hs, int n, u64 pk, int up) { // up: round up, so any traffic shows
	for (int k = 0; k < MIN(w, n); k++) pk = MAX(pk, hs[(n - 1 - k) & HM]);
	u64 r = up ? pk - 1 : 0;
	for (int k = 0; k < w; k++) { int a = w - 1 - k; v[k] = a < n ? (uint8_t)((hs[(n - 1 - a) & HM] * 100 + r) / pk) : 0; }
}
// LAB ■■■■  23% 113°F 3.2GHz: percent, temp and extra sit in fixed-width slots, so the meter never resizes as they change
static void head_row(int y, int x, int w, const char *lab, int pct, int temp, int g, const char *extra, uint32_t ec, int ewid) {
	char t[32] = ""; if (temp >= 0) snprintf(t, sizeof t, "%d°F", temp_f(temp));
	int tw = temp >= 0 ? 6 : 0, ew = extra ? ewid + 1 : 0, mw = w - 5 - 5 - tw - ew; // label + space, like VRAM
	if (mw < 2) { ew = 0; mw = w - 10 - tw; } // narrow: drop the extra, then the temp
	if (mw < 2) { tw = 0; mw = w - 10; }
	fg(N9); text(y, x, 4, lab); meter(y, x + 5, mw, pct, g);
	fg(gt[g][pct]); outf("%4d%%", pct);
	int xe = x + 5 + mw + 5 - 1;
	if (tw) { fg(N4); rtext(y, xe + tw, tw - 1, t); xe += tw; }
	if (ew) { fg(ec); rtext(y, xe + ew, ewid, extra); }
}
static void cpu_section(int x, int y, int w, int h) {
	char f[16] = ""; if (freq_mhz) snprintf(f, sizeof f, "%.1fGHz", freq_mhz / 1000.0);
	head_row(y, x, w, "CPU", cpct[0], temp_c, G_USE, f[0] ? f : 0, N8, 7); // 10.0GHz
	int cw = core_cell(), rows = h - 1; if (rows <= 0) return;
	int cols = MAX(1, MIN(ncpu, (w + 1) / (cw + 1))), crows = (ncpu + cols - 1) / cols; cols = (ncpu + crows - 1) / crows;
	int base = (w - (cols - 1)) / cols, rem = (w - (cols - 1)) % cols, lab = cw - 9, cx = x;
	uint8_t v[HN];
	for (int c = 0; c < cols; c++) {
		int ww = base + (c < rem), sw = MIN(ww - lab - 6, HN);
		for (int r = 0; r < MIN(crows, rows); r++) {
			int i = c * crows + r; if (i >= ncpu) break;
			fg(N4); mv(y + 1 + r, cx); outf("C%-*d", lab - 1, i);
			ring(v, chist + (size_t)(i + 1) * HN, sw); spark(y + 1 + r, cx + lab + 1, sw, v, G_USE);
			fg(gt[G_USE][cpct[i + 1]]); mv(y + 1 + r, cx + ww - 5); outf(" %3d%%", cpct[i + 1]);
		}
		cx += ww + 1;
	}
}
static void gpu_section(int x, int y, int w, int h) {
	char a[16], b[16], s[48] = "";
	if (g_watt >= 0) snprintf(s, sizeof s, "%dW", g_watt);
	head_row(y, x, w, "GPU", g_util, g_temp, G_USE, s[0] ? s : 0, N8, 4); // 999W
	if (h > 1) {
		size_s(a, g_vu); size_s(b, g_vt); snprintf(s, sizeof s, " %s/%s", a, b);
		int pct = g_vt ? (int)(g_vu * 100 / g_vt) : 0, sw = cells(s); if (w - 4 - sw < 2) snprintf(s, sizeof s, " %s", a), sw = cells(s);
		fg(N9); text(y + 1, x, 4, "VRAM"); meter(y + 1, x + 5, w - 5 - sw, pct, G_USE); fg(N4); outs(s);
	}
}
// stats above the graph (─) when there are rows for both, else right of it (│), else stats alone
static void split_box(int b, int srows, int sw_min, void (*sec)(int, int, int, int), const uint8_t *hist) {
	Rect r = R[b]; int ix = r.x + 1, iy = r.y + 1, iw = r.w - 2, ih = r.h - 2; uint8_t v[HN];
	if (ih - srows - 1 >= 3) {
		sec(ix, iy, iw, srows); hsep(r, iy + srows);
		ring(v, hist, MIN(iw, HN)); graph(iy + srows + 1, ix, MIN(iw, HN), ih - srows - 1, v, G_USE);
	} else if (iw - sw_min - 1 >= 16) {
		int gw = MIN(iw - sw_min - 1, HN); ring(v, hist, gw); graph(iy, ix, gw, ih, v, G_USE);
		vsep(r, ix + gw); sec(ix + gw + 1, iy, iw - gw - 1, ih);
	} else sec(ix, iy, iw, ih);
}
static void draw_cpu(void) {
	Rect r = R[B_CPU]; box(r); char s[48];
	int sec = (int)upt, d = sec / 86400; snprintf(s, sizeof s, d ? "%dd %02d:%02d:%02d" : "%.0d%02d:%02d:%02d", d, sec / 3600 % 24, sec / 60 % 60, sec % 60);
	int n = cells(s); if (n + 4 <= r.w) { fg(N8); text(r.y + r.h - 1, r.x + (r.w - n) / 2, n, s); }
	if (steal_seen) { char t[24]; snprintf(t, sizeof t, "steal %d%%", steal_pct); int m = cells(t); if (n + m + 8 <= r.w) { fg(steal_pct >= 5 ? N11 : steal_pct ? N13 : N3); text(r.y + r.h - 1, r.x + 2, m, t); } } // time the hypervisor gave this VM's cpus to others
	int cw = core_cell(), rows = MAX(1, r.h - 3), cols = (ncpu + rows - 1) / rows;
	split_box(B_CPU, 1 + core_rows(r.w - 2), MAX(30, cols * (cw + 1) - 1), cpu_section, chist);
}
static void draw_gpu(void) {
	box(R[B_GPU]);
	split_box(B_GPU, 2, 30, gpu_section, ghist);
}
static void mem_line(int y, int x, int w, const char *lab, u64 v, u64 tot) {
	char s[16]; size_s(s, v); int pct = tot ? (int)(v * 100 / tot) : 0;
	fg(N9); text(y, x, 5, lab); if (w > 12) meter(y, x + 6, w - 12, pct, G_USE);
	fg(N4); rtext(y, x + w - 1, 5, s);
}
static void draw_disks(int i0, int i1, int dx, int dy, int dw, int dh) { // disks [i0, i1): two rows each when they fit, else one
	int two = dh >= 2 * (i1 - i0);
	for (int i = i0, y = dy; i < i1 && y < dy + dh; i++) {
		Disk *d = &dk[i]; char u[16], t[16], a[48], rt[64]; size_s(u, d->used); size_s(t, d->tot);
		int pct = d->tot ? (int)(d->used * 100 / d->tot) : 0;
		if (two) { // name, io graph (read+write per second), rate, size / usage meter, used
			rw_s(a, d->rr, d->wr); if (d->itot) snprintf(rt, sizeof rt, "%s  %4s i%3d%%", a, t, (int)(d->iused * 100 / d->itot)); else snprintf(rt, sizeof rt, "%s  %4s      ", a, t); // i: inodes used (none on btrfs) // fixed width: the graph never shifts
			int rw = cells(rt), nw = MIN(cells(d->name), MAX(1, MIN(dw / 3, dw - rw - 1))), spw = MIN(dw - nw - rw - 2, HN);
			fg(N7); text(y, dx, nw, d->name); fg(N4); rtext(y, dx + dw - 1, dw - nw - 1, rt);
			if (spw >= 4) { uint8_t v[HN]; scale(v, spw, d->ioh, ns, 1000000, 0); spark(y, dx + nw + 1, spw, v, G_USE); }
			meter(y + 1, dx, dw - 6, pct, G_USE); fg(N4); rtext(y + 1, dx + dw - 1, 5, u); y += 2;
		} else { fg(N7); text(y, dx, 5, d->name); if (dw > 12) meter(y, dx + 6, dw - 12, pct, G_USE); fg(N4); rtext(y, dx + dw - 1, 5, u); y++; }
	}
}
static void draw_mem(void) {
	Rect r = R[B_MEM]; box(r);
	int ix = r.x + 1, iy = r.y + 1, iw = r.w - 2, ih = r.h - 2, side = iw >= 48 && nd, mw = side ? iw / 2 : iw;
	int nm = MIN(mem_rows(), ih), y = iy; // priority: avail, pressure, swap
	int psi = psi_on() && nm > 1, swp = sw_tot && nm > 1 + psi; char s[48];
	mem_line(y++, ix, mw, "Avail", m_avail, m_tot);
	if (swp) { // swap use + its traffic in one row, the traffic slot kept even when idle
		if (mw > 26) {
			char u[16]; size_s(u, sw_tot - sw_free); rw_s(s, sw_inr, sw_outr);
			fg(N9); text(y, ix, 5, "Swap"); meter(y, ix + 6, mw - 24, (int)((sw_tot - sw_free) * 100 / sw_tot), G_USE);
			fg(N13); rtext(y, ix + mw - 7, 11, s); fg(N4); rtext(y, ix + mw - 1, 5, u);
		} else mem_line(y, ix, mw, "Swap", sw_tot - sw_free, sw_tot);
		y++;
	}
	if (psi) { // pressure avg10, some (any task stalled) / full (all stalled), arrow: trend since the last tick
		double v[2] = {psi_some, psi_full}, o[2] = {psi_some0, psi_full0}; int xx = ix;
		fg(N9); text(y, xx, 5, "PSI"); xx += 6;
		for (int k = 0; k < 2; k++) {
			snprintf(s, sizeof s, "%s%s%5.1f%%", k ? "full " : "some ", v[k] > o[k] ? "↑" : v[k] < o[k] ? "↓" : " ", v[k]);
			fg(v[k] >= 10 ? N11 : v[k] > 0 ? N13 : N4); xx += text(y, xx, ix + mw - xx, s) + 2;
		}
		y++;
	}
	if (!nd) return;
	if (side) { // right column first; disks it can't fit two rows each continue on the left, under avail/swap/psi
		vsep(r, ix + mw); int rd = MIN(nd, ih / 2), lh = ih - nm;
		if (rd < nd && lh < 2 * (nd - rd)) rd = nd; // left too short: all on the right, one row each
		draw_disks(0, rd, ix + mw + 1, iy, iw - mw - 1, ih);
		if (rd < nd) draw_disks(rd, nd, ix, iy + nm, mw, lh);
	} else if (ih - nm >= 2) { hsep(r, iy + nm); draw_disks(0, nd, ix, iy + nm + 1, iw, ih - nm - 1); }
}
// rate, total, peak: up hangs from the top row, down stands on the bottom row; short of rows, the rest joins the last line
static void net_stats(int x, int y, int w, int h, int k) {
	if (h <= 0) return;
	char a[16], s[3][48]; static const uint32_t c[3] = {N6, N4, N4};
	size_s(a, k ? n_dn : n_up); snprintf(s[0], 48, "%s %s/s", k ? "↓" : "↑", a);
	size_s(a, k ? n_rx : n_tx); snprintf(s[1], 48, "Σ %s", a);
	size_s(a, k ? n_dnk : n_upk); snprintf(s[2], 48, "%s %s/s", k ? "⤓" : "⤒", a);
	int n = MIN(h, 3), bw = 0;
	for (int pass = 0; pass < 2; pass++) { // pass 0: widest line; then blank a box one cell wider so the graph never touches the text
		if (pass) { static const char sp[] = "                                                                "; for (int i = 0; i < n; i++) text(k ? y + h - 1 - i : y + i, x, MIN(bw + 1, w), sp); }
		for (int i = 0; i < n; i++) {
			int yy = k ? y + h - 1 - i : y + i, xx = x;
			for (int j = i; j < (i == n - 1 ? 3 : i + 1); j++) { // last line: the leftovers, if they fit
				int l = cells(s[j]); if (j > i && xx + l > x + w) break;
				if (pass) { fg(c[j]); text(yy, xx, x + w - xx, s[j]); }
				bw = MAX(bw, xx + MIN(l, x + w - xx) - x); xx += l + 2;
			}
		}
	}
}
static void draw_net(void) {
	Rect r = R[B_NET]; box(r);
	int ix = r.x + 1, iy = r.y + 1, iw = r.w - 2, ih = r.h - 2, uh = ih / 2, sw = 0;
	if (ih < 6 && iw >= 18 + 1 + 16) { sw = 18; vsep(r, ix + sw); } // short box: stats in their own column, left of the graph
	int gx = ix + (sw ? sw + 1 : 0), gw = MIN(iw - (sw ? sw + 1 : 0), HN);
	uint8_t v[HN]; const u64 *hs[2] = {uph, dnh};
	for (int k = 0; k < 2; k++) {
		int gy = k ? iy + uh : iy, gh = k ? ih - uh : uh; if (gh <= 0) continue;
		scale(v, gw, hs[k], ns, 10000, 1);
		if (k) graph_down(gy, gx, gw, gh, v, G_DN); else graph(gy, gx, gw, gh, v, G_UP);
	}
	net_stats(ix, iy, sw ? sw : iw, uh, 0); net_stats(ix, iy + uh, sw ? sw : iw, ih - uh, 1);
}
static char *d2(char *s, unsigned v) { s[0] = ':'; s[1] = '0' + v / 10; s[2] = '0' + v % 10; s[3] = 0; return s + 3; } // ":%02u", v < 100
static void hms(char *s, u64 t) { // seconds: 42s 3:07 1:02:03 4d
	if (t < 60) s = utoa(s, t), s[0] = 's', s[1] = 0; else if (t < 3600) d2(utoa(s, t / 60), t % 60);
	else if (t < 86400) d2(d2(utoa(s, t / 3600), t / 60 % 60), t % 60); else s = utoa(s, (unsigned)(t / 86400)), s[0] = 'd', s[1] = 0;
}
static int fx0, fx_end, fy, fy_end; // field() flow area: columns fx0..fx_end-1, rows fy..fy_end-1
static void field(const char *sym, const char *val, uint32_t vc) { // symbol + value, wraps to the next row, skipped when out of room
	int n = cells(sym) + cells(val);
	if (cx + 1 + n > fx_end) { if (cx + 1 == fx0 || fy + 1 >= fy_end) return; mv(++fy, fx0); if (fx0 + n > fx_end) return; }
	fg(N9); outs(sym); fg(vc); outs(val); erase(MIN(2, fx_end - cx - 1));
}
// detail rows above the list (it keeps 5+): stats row, then cpu/mem/io/net graphs of 2 or 1 rows, or the stats row alone
static u64 det_cpu[HN], det_mem[HN], det_io[HN], det_net[HN], det_up[HN], det_dn[HN], det_sent, det_recv; // histories since selected (det_n samples), bytes sent/received since
static int det_has_net(void) { // no tcp traffic since selected (a cgroup: no network namespace of its own): no NET row
	if (det_pid < 0) { int c = cg_find(det_pid); return c >= 0 && cg[c].netns; }
	int i = find(det_pid); return i >= 0 && (det_sent || det_recv || ps[i].nt || ps[i].nr);
}
static int det_rows(int ih) { int n = !det_has_net(); if (det_pid < 0) return ih >= 22 ? 10 - 2 * n : ih >= 14 ? 7 - n : ih >= 10 ? 3 : ih >= 8 ? 1 : 0; return ih >= 20 ? 8 - 2 * n : ih >= 12 ? 5 - n : ih >= 8 ? 1 : 0; } // stats + cpu 2, mem 2, io 1, net 2; or 1 row each; or stats
static int det_fds, det_nino, det_np, det_port[16]; // det_port: port * 2 + udp
static unsigned det_ino[512]; // socket inodes of the selected process
static u64 det_swap; static char det_cwd[256];
static void det_listen(int fam, int proto, unsigned states) { // its listening tcp / bound udp ports, from sock_diag
	struct { struct nlmsghdr nh; struct inet_diag_req_v2 r; } q = {{sizeof q, SOCK_DIAG_BY_FAMILY, NLM_F_REQUEST | NLM_F_DUMP, 0, 0},
		{.sdiag_family = fam, .sdiag_protocol = proto, .idiag_states = states}};
	if (send(fd_diag, &q, sizeof q, 0) < 0) return;
	static char b[1 << 15];
	for (;;) {
		int n = (int)recv(fd_diag, b, sizeof b, 0); if (n <= 0) return;
		for (int o = 0; o + (int)sizeof(struct nlmsghdr) <= n;) {
			struct nlmsghdr *h = (void *)(b + o); int hl = (int)h->nlmsg_len;
			if (hl < (int)sizeof *h || o + hl > n || h->nlmsg_type == NLMSG_DONE || h->nlmsg_type == NLMSG_ERROR) return;
			o += (hl + 3) & ~3;
			struct inet_diag_msg *m = (void *)((char *)h + NLMSG_HDRLEN); if (hl < (int)(NLMSG_HDRLEN + sizeof *m)) continue;
			int pt = ntohs(m->id.idiag_sport) * 2 + (proto == IPPROTO_UDP), k = 0, own = 0;
			for (int j = 0; j < det_nino && !own; j++) own = det_ino[j] == m->idiag_inode;
			if (!own || pt < 2) continue;
			while (k < det_np && det_port[k] != pt) k++;
			if (k == det_np && det_np < 16) det_port[det_np++] = pt;
		}
	}
}
static void det_record(int fresh) { // fresh: a new target, recorded right away from this tick's data, so it never waits for the next tick
	if (det && det_pid < 0) { // a cgroup: cpu in hundredths of a percent
		int c = cg_find(det_pid); if (c < 0) return;
		CG *g = &cg[c]; int k = det_n++ & HM; if (det_n == 1) det_sent = det_recv = 0;
		det_cpu[k] = (u64)(g->cpu * 100 + 0.5f); det_mem[k] = g->mem; det_io[k] = g->rr + g->wr; det_net[k] = g->nr + g->nt; det_up[k] = g->nt; det_dn[k] = g->nr;
		if (!fresh) det_sent += (u64)(g->nt * dt), det_recv += (u64)(g->nr * dt);
		return;
	}
	int i = det ? find(det_pid) : -1; if (i < 0) return;
	P *p = &ps[i]; int k = det_n++ & HM;
	if (!k && det_n == 1) det_sent = det_recv = 0;
	det_cpu[k] = (u64)MIN(p->cpu + 0.5f, 100); det_mem[k] = p->rss; det_io[k] = p->rr + p->wr; det_net[k] = p->nr + p->nt; det_up[k] = p->nt; det_dn[k] = p->nr;
	if (!fresh) det_sent += (u64)(p->nt * dt), det_recv += (u64)(p->nr * dt); // Σ since selected starts at 0
	char path[32]; snprintf(path, sizeof path, "/proc/%d/fd", det_pid); det_fds = -1; // open files: unreadable for other users
	DIR *d = opendir(path); struct dirent *e;
	det_nino = 0; char l[64];
	if (d) {
		det_fds = 0;
		while ((e = readdir(d))) {
			if (e->d_name[0] == '.') continue;
			det_fds++;
			ssize_t n = readlinkat(dirfd(d), e->d_name, l, sizeof l - 1);
			if (n > 8 && !memcmp(l, "socket:[", 8) && det_nino < 512) { l[n] = 0; det_ino[det_nino++] = (unsigned)strtoul(l + 8, 0, 10); }
		}
		closedir(d);
	}
	det_np = 0; // ports: tcp listen, udp bound (unconnected)
	if (det_nino && fd_diag >= 0) { det_listen(AF_INET, IPPROTO_TCP, 1 << 10); det_listen(AF_INET6, IPPROTO_TCP, 1 << 10); det_listen(AF_INET, IPPROTO_UDP, 1 << 7); det_listen(AF_INET6, IPPROTO_UDP, 1 << 7); }
	snprintf(path, sizeof path, "/proc/%d/cwd", det_pid); ssize_t cn = readlink(path, det_cwd, sizeof det_cwd - 1); det_cwd[cn > 0 ? cn : 0] = 0;
	const char *home = getenv("HOME"); size_t hl = home ? strlen(home) : 0;
	if (!strncmp(det_cwd, "/nix/store/", 11) && strlen(det_cwd) > 44 && det_cwd[43] == '-') { memmove(det_cwd, det_cwd + 44, strlen(det_cwd + 44) + 1); memmove(det_cwd + 6, det_cwd, strlen(det_cwd) + 1); memcpy(det_cwd, "store/", 6); } // /nix/store/<hash>-pkg/x → store/pkg/x
	if (hl > 1 && !strncmp(det_cwd, home, hl) && (!det_cwd[hl] || det_cwd[hl] == '/')) { det_cwd[0] = '~'; memmove(det_cwd + 1, det_cwd + hl, strlen(det_cwd + hl) + 1); }
	snprintf(path, sizeof path, "/proc/%d/status", det_pid); det_swap = 0; // VmSwap kB: unreadable for kernel threads
	char sb[2048]; int sf = open(path, O_RDONLY | O_CLOEXEC), sn = rd(sf, sb, sizeof sb); if (sf >= 0) close(sf);
	char *v = sn > 0 ? strstr(sb, "VmSwap:") : 0; if (v) det_swap = strtoull(v + 7, 0, 10) * 1024;
}
#define DVW 15 // value slot (widest: net "↑ 3.2K/s Σ 12M") right of the detail graphs: one width, so the graphs line up
static void det_scale(uint8_t *v, int gw, const u64 *hs, u64 pk) { scale(v, gw, hs, det_n, pk, 1); } // history since selected, rounded up
// cpu/mem, like the cpu/gpu boxes: graph rows, then LAB ■■■■ value; a single row keeps LAB graph value
static void det_meter(int y, int x, int w, int h, const char *lab, const u64 *hs, u64 pk, int pct, const char *val, uint32_t vc) {
	uint8_t v[HN]; int yb = y + h - 1;
	if (h >= 2) { int gw = MIN(w - 5, HN); det_scale(v, gw, hs, pk); graph(y, x + 5, gw, h - 1, v, G_USE); meter(yb, x + 5, w - 5 - DVW - 1, pct, G_USE); }
	else { int gw = MIN(w - 5 - DVW - 1, HN); det_scale(v, gw, hs, pk); graph(y, x + 5, gw, 1, v, G_USE); }
	fg(N9); text(yb, x, 4, lab); fg(vc); rtext(yb, x + w - 1, DVW, val);
}
// io, like the disk rows: LAB graph value, value by the baseline
static void det_graph(int y, int x, int w, int h, const char *lab, const u64 *hs, u64 pk, const char *val) {
	int gw = MIN(w - 5 - DVW - 1, HN); if (gw < 2 || h < 1) return;
	uint8_t v[HN]; det_scale(v, gw, hs, pk); graph(y, x + 5, gw, h, v, G_USE);
	fg(N9); text(y + h - 1, x, 4, lab); fg(N4); rtext(y + h - 1, x + w - 1, DVW, val);
}
// net, like the net box: upload stands on the middle, download hangs from it; one row: their sum
static void det_netg(int y, int x, int w, int h, u64 up, u64 dn) { // slot: "↑   3K/s Σ 12M ", rate then egress, both fixed width
	int gw = MIN(w - 5 - DVW - 1, HN), uh = h / 2, sx = x + w - DVW; uint8_t v[HN]; char a[16], s[48];
	if (h >= 2) {
		det_scale(v, gw, det_up, 10000); graph(y, x + 5, gw, uh, v, G_UP);
		det_scale(v, gw, det_dn, 10000); graph_down(y + uh, x + 5, gw, h - uh, v, G_DN);
		fg(N9); text(y + uh - 1, x, 4, "NET");
		for (int k = 0; k < 2; k++) { // Σ: since selected
			int yy = y + uh - 1 + k; size_s(a, k ? dn : up); snprintf(s, sizeof s, "%s %s/s", k ? "↓" : "↑", a); fg(N6); text(yy, sx, 8, s); // value by its arrow, padding right
			size_s(a, k ? det_recv : det_sent); snprintf(s, sizeof s, "Σ %s", a); fg(N4); text(yy, sx + 9, DVW - 9, s);
		}
	} else {
		det_scale(v, gw, det_net, 10000); graph(y, x + 5, gw, 1, v, G_UP);
		fg(N9); text(y, x, 4, "NET"); rw_s(s, dn, up); fg(N6); text(y, sx, DVW, s);
	}
}
// a cgroup's detail: its accounting in up to 3 flowing rows (⤓ ⤒: min, max since first seen), then cpu/mem/io/net graphs
static void pct_s(char *s, float v) { sprintf(s, v < 9.95f ? "%.1f%%" : "%.0f%%", v); }
static void cg_detail(int x, int y, int w, int h) {
	int c = cg_find(det_pid); if (c < 0) return;
	CG *g = &cg[c]; char a[64], b[16], d[16];
	int sr = h >= 3 ? 3 : 1; fx0 = x; fx_end = x + w; fy = y; fy_end = y + sr; mv(y, x);
	if (g->user[0]) field("", g->user, N7);
	if (g->start != ~0ull) { char u[16]; hms(u, upt > (double)g->start / hz ? (u64)(upt - (double)g->start / hz) : 0); field("up ", u, N6); } // its oldest process: an instance's start
	snprintf(a, sizeof a, "%d", g->nproc); field("procs ", a, N6);
	if (g->fd[CF_PIDS] >= 0) { if (g->pids_max) snprintf(a, sizeof a, "%llu/%llu ⤒%llu", (unsigned long long)g->pids, (unsigned long long)g->pids_max, (unsigned long long)g->pids_hi); else snprintf(a, sizeof a, "%llu ⤒%llu", (unsigned long long)g->pids, (unsigned long long)g->pids_hi); field("pids ", a, g->pids_max && g->pids * 10 >= g->pids_max * 9 ? N11 : N6); }
	pct_s(b, g->cpu); field("cpu ", b, N6);
	if (g->n > 1) { pct_s(b, g->cpu_lo); pct_s(d, g->cpu_hi); snprintf(a, sizeof a, "⤓%s ⤒%s", b, d); field("", a, N4); }
	if (g->cores > 0) { snprintf(a, sizeof a, "%.2g cores", g->cores); field("limit ", a, N6); }
	if (g->thr_hi > 0) { pct_s(b, g->thr); pct_s(d, g->thr_hi); snprintf(a, sizeof a, "%s ⤒%s", b, d); field("throttled ", a, g->thr > 0 ? N13 : N4); }
	hms(b, g->usage / 1000000); field("cpu time ", b, N6);
	if (g->fd[CF_MEM] >= 0) {
		size_s(b, g->mem); if (g->mem_max) { size_s(d, g->mem_max); snprintf(a, sizeof a, "%s/%s", b, d); } else snprintf(a, sizeof a, "%s", b);
		field("mem ", a, g->mem_max && g->mem * 10 >= g->mem_max * 9 ? N11 : N6);
		size_s(b, g->mem_lo); size_s(d, g->mem_hi); snprintf(a, sizeof a, "⤓%s ⤒%s", b, d); field("", a, N4);
		if (g->peak) { size_s(b, g->peak); field("peak ", b, N6); }
	}
	size_s(b, g->anon); field("anon ", b, N6); size_s(b, g->file); field("file ", b, N6); size_s(b, g->kern); field("kernel ", b, N6);
	if (g->swap_max) { size_s(b, g->swap); size_s(d, g->swap_max); int sp = (int)(g->swap * 100 / g->swap_max); snprintf(a, sizeof a, "%s/%s %d%%", b, d, sp); field("swap ", a, sp >= 90 ? N11 : sp ? N13 : N6); } // of memory.swap.max
	else if (g->swap) { size_s(b, g->swap); field("swap ", b, N13); }
	if (g->ev_high || g->ev_max || g->ev_oom || g->ev_kill) { // memory.events: reclaim at high, hits of max, OOMs, OOM kills
		snprintf(a, sizeof a, "high %llu max %llu oom %llu kill %llu", (unsigned long long)g->ev_high, (unsigned long long)g->ev_max, (unsigned long long)g->ev_oom, (unsigned long long)g->ev_kill);
		field("events ", a, g->ev_kill || g->ev_oom ? N11 : N13);
	}
	rw_s(a, g->rr, g->wr); field("io ", a, N6);
	if (g->io_hi) { size_s(b, g->io_hi); snprintf(a, sizeof a, "⤒%s/s", b); field("", a, N4); }
	size_s(b, g->rb); size_s(d, g->wb); snprintf(a, sizeof a, "↓%s ↑%s", b, d); field("Σ ", a, N4);
	static const char *const pn[3] = {"cpu ", "mem ", "io "};
	for (int k = 0; k < 3; k++) if (g->fd[CF_PCPU + k] >= 0 && g->psi_hi[k] > 0) { // pressure some avg10 and its max
		pct_s(b, g->psi[k]); pct_s(d, g->psi_hi[k]); snprintf(a, sizeof a, "%s ⤒%s", b, d);
		char l[16]; snprintf(l, sizeof l, "psi %s", pn[k]); field(l, a, g->psi[k] >= 10 ? N11 : g->psi[k] > 0 ? N13 : N4);
	}
	if (g->netns) { size_s(b, g->rx); size_s(d, g->tx); snprintf(a, sizeof a, "↓%s ↑%s", b, d); field("net Σ ", a, N6); if (g->net_hi) { size_s(b, g->net_hi); snprintf(a, sizeof a, "⤒%s/s", b); field("", a, N4); } }
	if (g->q_lim || g->q_used) { size_s(b, g->q_used); size_s(d, g->q_lim); snprintf(a, sizeof a, g->q_lim ? "%s/%s" : "%s", b, d); field("disk ", a, g->q_lim && g->q_used * 10 >= g->q_lim * 9 ? N11 : N6); }
	if (g->qi_lim || g->qi_used) { snprintf(a, sizeof a, g->qi_lim ? "%llu/%llu %llu%%" : "%llu", (unsigned long long)g->qi_used, (unsigned long long)g->qi_lim, (unsigned long long)(g->qi_lim ? g->qi_used * 100 / g->qi_lim : 0)); field("inodes ", a, g->qi_lim && g->qi_used * 10 >= g->qi_lim * 9 ? N11 : N6); } // files and directories against the quota
	int net = g->netns != 0; if (h - sr < 4 - !net) return;
	int full = h - sr >= 7 - 2 * !net, gy = y + sr;
	float lim = g->cores > 0 ? g->cores * 100 / ncpu : 100; int pc = (int)MIN(g->cpu * 100 / lim + 0.5f, 100); // meters: share of its limits
	int mp = g->mem_max ? (int)MIN(g->mem * 100 / g->mem_max, 100) : m_tot ? (int)(g->mem * 100 / m_tot) : 0;
	pct_s(a, g->cpu); det_meter(gy, x, w, 1 + full, "CPU", det_cpu, 100, pc, a, gt[G_USE][pc]); gy += 1 + full;
	size_s(a, g->mem); det_meter(gy, x, w, 1 + full, "MEM", det_mem, 10000000, mp, a, N4); gy += 1 + full;
	rw_s(a, g->rr, g->wr); det_graph(gy, x, w, 1, "IO", det_io, 1000000, a); gy++;
	if (net) det_netg(gy, x, w, 1 + full, g->nt, g->nr);
}
static void detail(int x, int y, int w, int h) { // Enter: the selected process (follows the selection), above the list; its name is the selected row
	if (det_pid < 0) { cg_detail(x, y, w, h); return; }
	int i = find(det_pid); if (i < 0) return;
	P *p = &ps[i]; char a[48], b[16];
	static const char *const stn[128] = {['R'] = "running", ['S'] = "sleeping", ['D'] = "disk wait", ['Z'] = "zombie", ['T'] = "stopped", ['t'] = "traced", ['I'] = "idle", ['X'] = "dead"};
	fx0 = x; fx_end = x + w; fy = y; fy_end = y + 1; mv(y, x);
	field("", stn[p->st & 127] ? stn[p->st & 127] : "?", p->st == 'R' ? N14 : p->st == 'D' || p->st == 'Z' ? N13 : N4);
	hms(b, upt > (double)p->start / hz ? (u64)(upt - (double)p->start / hz) : 0); snprintf(a, sizeof a, "%-5s", b); field("age ", a, N6);
	hms(b, p->ticks / hz); snprintf(a, sizeof a, "%-5s", b); field("cpu time ", a, N6);
	snprintf(a, sizeof a, "%-3d", p->thr); field("threads ", a, N6);
	if (det_n && det_fds >= 0) { snprintf(a, sizeof a, "%-4d", det_fds); field("files ", a, N6); }
	if (p->iofd >= 0) { size_s(b, p->ior); snprintf(a, sizeof a, "%-4s", b); field("read ", a, N6); size_s(b, p->iow); snprintf(a, sizeof a, "%-4s", b); field("written ", a, N6); }
	if (det_n && det_swap) { size_s(b, det_swap); field("swap ", b, N13); }
	if (det_n && det_np) { // ports, udp marked u
		char ps_[96]; int o = 0; for (int k = 0; k < det_np && o < 80; k++) o += snprintf(ps_ + o, sizeof ps_ - o, "%s%d%s", k ? " " : "", det_port[k] / 2, det_port[k] & 1 ? "u" : "");
		field("ports ", ps_, N6);
	}
	if (det_n && det_cwd[0]) { // cwd, cut from the left to the room left on the row
		int room = fx_end - cx - 1 - 1 - 4, c = cells(det_cwd); const char *s = det_cwd;
		if (room >= 8) { char t[260]; if (c > room) { while (c > room - 1) c -= (*++s & 0xC0) != 0x80; snprintf(t, sizeof t, "…%s", s); } else snprintf(t, sizeof t, "%s", s); field("cwd ", t, N4); }
	}
	int net = det_has_net(); if (h < 5 - !net) return;
	int full = h >= 8 - 2 * !net, gy = y + 1, pc = (int)MIN(p->cpu + 0.5f, 100), mp = m_tot ? (int)(p->rss * 100 / m_tot) : 0; // full: graph row + bar row each, net up + down
	snprintf(a, sizeof a, "%3d%%", pc); det_meter(gy, x, w, 1 + full, "CPU", det_cpu, 100, pc, a, gt[G_USE][pc]); gy += 1 + full;
	size_s(a, p->rss); det_meter(gy, x, w, 1 + full, "MEM", det_mem, 100000000, MIN(mp, 100), a, N4); gy += 1 + full;
	rw_s(a, p->rr, p->wr); det_graph(gy, x, w, 1, "IO", det_io, 1000000, p->iofd >= 0 ? a : ""); gy++;
	if (net) det_netg(gy, x, w, 1 + full, p->nt, p->nr);
}
static void draw_proc(void) {
	Rect r = R[B_PROC]; box(r);
	int ix = r.x + 1, iy = r.y + 1, iw = r.w - 2, ih = r.h - 2;
	char s[96]; int xe = r.x + r.w - 2;
	if (det) { // detail on top when the list keeps 5+ rows
		int dh = det_rows(ih); // graphs + data, or one data line
		if (dh) { hsep(r, iy + dh); detail(ix, iy, iw, dh); iy += dh + 1; ih -= dh + 1; }
	}
	int rows = ih - 1;
	int nw = iw - 12, thr = 0, tm = 0, io = 0, net = 0; // optional columns only while the name keeps 20 cells
	if (nw - 6 >= 20) io = 1, nw -= 6;
	if (nw - 6 >= 20) net = 1, nw -= 6;
	if (nw - 6 >= 20) tm = 1, nw -= 6;
	if (nw - 5 >= 20) thr = 1, nw -= 5;
	io_on = io; net_on = net; // a column appears: rates fill in from the next tick
	int x = ix + nw;
	// headers: symbols, the sort column bold dark blue with its direction
	#define HDR(k, w_, sym) do { snprintf(s, sizeof s, "%s%s", sym, skey == (k) ? (srev ? "▴" : "▾") : ""); fg(skey == (k) ? N10 : N9); cur_at = skey == (k); rtext(iy, x + (w_), (w_), s); cur_at = 0; } while (0)
	snprintf(s, sizeof s, "Name%s", skey == K_NAME ? (srev ? "▴" : "▾") : ""); fg(skey == K_NAME ? N10 : N9); cur_at = skey == K_NAME; text(iy, ix, nw, s); cur_at = 0;
	if (thr) { HDR(K_THR, 4, "Thr"); x += 5; }
	if (tm) { HDR(K_TIME, 5, "Time"); x += 6; }
	if (io) { HDR(K_IO, 5, "IO/s"); x += 6; }
	if (net) { HDR(K_NET, 5, "Net"); x += 6; }
	HDR(K_MEM, 5, "Mem"); x += 6;
	HDR(K_CPU, 5, "CPU%");
	#undef HDR
	if (sel >= 0) { if (sel < off) off = sel; if (sel >= off + rows) off = sel - rows + 1; } else off = 0;
	off = MAX(0, MIN(off, ndl - rows));
	for (int k = 0; k < rows && off + k < ndl; k++) {
		int y = iy + 1 + k, i = dl[off + k], selr = off + k == sel; const P *p = i >= 0 ? &ps[i] : 0; const CG *g = p ? 0 : &cg[-2 - i];
		if (selr) { bg(N3); mv(y, ix); erase(iw); cur_at = 1; }
		int fd = selr ? 0 : MIN(abs(off + k - (sel < 0 ? off : sel)), rows); // like btop: fade with distance from the selection (the top if none) over the visible rows, to inactive N3
		uint32_t c = selr ? N6 : lerp(N4, N3, fd, MAX(rows, 1)), sc = selr ? N10 : lerp(N10, N3, fd, MAX(rows, 1)); // sc: the sort column, bold on the selected row
		#define COL(k_) fg(skey == (k_) ? sc : c)
		// a cgroup's columns: pids, its cpu time, io, its network namespace's traffic, memory.current, cpu
		int thv = p ? p->thr : (int)g->pids; u64 sec = p ? p->ticks / hz : g->usage / 1000000, iov = p ? p->rr + p->wr : g->rr + g->wr;
		u64 nv = p ? p->nr + p->nt : g->nr + g->nt, mv_ = p ? p->rss : g->mem; float cv = p ? p->cpu : g->cpu; char st = p ? p->st : 'S';
		char nm[200]; int n = 0;
		for (int l = 1; l < ddep[off + k] && n < 120; l++) n = stpcpy(nm + n, last(off + k, l) ? "  " : "│ ") - nm;
		if (ddep[off + k]) n = stpcpy(nm + n, last(off + k, ddep[off + k]) ? "└ " : "├ ") - nm;
		const char *nsrc = p ? p->name : g->label; int nl = MIN((int)strlen(nsrc), (int)sizeof nm - n - 1); memcpy(nm + n, nsrc, nl); nm[n + nl] = 0; // cut to fit, like snprintf
		if (g && !selr) fg(skey == K_NAME ? sc : lerp(N7, N3, fd, MAX(rows, 1))); else COL(K_NAME); // cgroups in frost green
		if (st != 'S') { // not sleeping: state after the name, kept visible by clipping the name instead
			char t[8] = {' ', '(', st, ')', 0};
			int nc = text(y, ix, nw - 4, nm); text(y, ix + nc, 4, t);
		} else text(y, ix, nw, nm);
		x = ix + nw;
		if (thr) { COL(K_THR); itoa(s, thv); rtext(y, x + 4, 4, s); x += 5; }
		if (tm) { COL(K_TIME); hms(s, sec); if (cells(s) > 5) { char *e = utoa(s, (unsigned)(sec / 3600)); e[0] = 'h'; e[1] = 0; } rtext(y, x + 5, 5, s); x += 6; }
		if (io) { COL(K_IO); if (iov) { size_s(s, iov); rtext(y, x + 5, 5, s); } x += 6; }
		if (net) { COL(K_NET); if (nv) { size_s(s, nv); rtext(y, x + 5, 5, s); } x += 6; }
		COL(K_MEM); if (mv_ || p) { size_s(s, mv_); rtext(y, x + 5, 5, s); } x += 6;
		COL(K_CPU); if (!__builtin_signbit(cv) && cv < 1e15f) (cv < 9.95f ? fix1 : fix0)(s, cv); else snprintf(s, sizeof s, cv < 9.95f ? "%.1f" : "%.0f", cv);
		rtext(y, x + 5, 5, s);
		#undef COL
		if (selr) bg(DEF), cur_at = 0;
	}
	int yb = r.y + r.h - 1, xl = r.x + 2; xe = r.x + r.w - 2;
	if (sel >= 0) { snprintf(s, sizeof s, "%d/%d", sel + 1, ndl); blabel(yb, &xe, xl, s, N3); }
	if (prompt && sel >= 0 && dl[sel] >= 0) { snprintf(s, sizeof s, "%s %s (y)?", prompt == SIGKILL ? "KILL" : "TERM", ps[dl[sel]].name); fg(N11); text(yb, xl, xe - xl, s); }
	if (sigmenu && sel >= 0 && dl[sel] >= 0) { // s: signal menu over the list, titled with the target
		int mw = MAX(18, MIN(cells(ps[dl[sel]].name) + 4, r.w - 2)), mh = NSIG_M + 2, mx = r.x + MAX(1, (r.w - mw) / 2), my = r.y + MAX(1, (r.h - mh) / 2);
		if (mh > r.h - 2) mh = r.h - 2;
		box((Rect){mx, my, mw, mh});
		for (int i = 0; i < mh - 2; i++) {
			int on = i == sig_i, y = my + 1 + i;
			bg(on ? N3 : N1); cur_at = on; fg(N3); mv(y, mx + 1); erase(mw - 2); // padding in the border's color: no color switch at the edges
			fg(on ? N6 : N9); snprintf(s, sizeof s, " %2d ", sigs[i].n); text(y, mx + 1, 4, s);
			fg(sigs[i].n == SIGKILL ? N11 : on ? N6 : N4); text(y, mx + 5, mw - 6, sigs[i].name);
			bg(DEF); cur_at = 0;
		}
		cur_at = 1; fg(N7); text(my, mx + 2, mw - 4, ps[dl[sel]].name); cur_at = 0;
	}
	else if (filtering || filt[0]) { snprintf(s, sizeof s, "/%s%s", filt, filtering ? "█" : ""); fg(N6); text(yb, xl, xe - xl, s); }
}
static void center(int y, const char *s) { int n = cells(s); if (n <= W) text(y, (W - n) / 2 + 1, n, s); }
static void draw(void) {
	frame_begin();
	if (small) { // too small: needed size, no words
		fg(N4);
		char s[48]; snprintf(s, sizeof s, "%dx%d < %dx%d", W, H, need_w, need_h); center(H / 2, s);
	} else if (shown) {
		if (HAS(shown, B_CPU)) draw_cpu();
		if (HAS(shown, B_GPU)) draw_gpu();
		if (HAS(shown, B_MEM)) draw_mem();
		if (HAS(shown, B_NET)) draw_net();
		if (HAS(shown, B_PROC)) draw_proc();
	}
	frame_end();
}

// ── terminal + events ───────────────────────────────────────────────────────────────────────────────
static struct termios tio0;
static void term_size(void) {
	struct winsize ws; if (!ioctl(1, TIOCGWINSZ, &ws)) W = ws.ws_col, H = ws.ws_row;
	layout();
}
static void restore(void) { raw("\x1b[?2031l\x1b[0m\x1b[?25h\x1b[?1049l", 26); flush(); tcsetattr(0, TCSAFLUSH, &tio0); }
static void move_sel(int to) {
	if (!ndl) return;
	sel = MAX(0, MIN(to, ndl - 1)); prompt = 0;
	int k = rkey(dl[sel]); if (sel_pid != k && det) det_pid = k, det_n = 0, det_due = 1; // the detail follows the selection
	sel_pid = k;
}
static int key(const char *b, int n) { // returns 0 to quit
	for (int i = 0; i < n; i++) {
		unsigned char c = b[i]; int seq = 0;
		if (i + 9 <= n && !memcmp(b + i, "\x1b[?997;", 7) && b[i + 8] == 'n') { // theme flipped (mode 2031): 1 dark, 2 light; repaint every cell
			light = b[i + 7] == '2'; if (front) memset(front, 0, sizeof *front * (W * H + 1)); i += 8; continue;
		}
		if (c == 27 && i + 1 < n && b[i + 1] == '[') { // CSI: arrows, PgUp/PgDn, Home/End
			int j = i + 2; while (j < n && (isdigit((unsigned char)b[j]) || b[j] == ';')) j++;
			if (j < n) {
				char f = b[j]; int num = atoi(b + i + 2); i = j;
				seq = f == 'A' ? 'k' : f == 'B' ? 'j' : f == 'C' ? 'l' : f == 'D' ? 'h' : f == 'H' ? 'g' : f == 'F' ? 'G'
					: f == '~' ? (num == 5 ? 'u' : num == 6 ? 'd' : num == 1 || num == 7 ? 'g' : num == 4 || num == 8 ? 'G' : 0) : 0;
				if (!seq) continue;
				c = 0;
			} else i = n;
		}
		if (filtering && !seq) {
			int l = strlen(filt);
			if (c == 27) filt[0] = 0, filtering = 0;
			else if (c == 13 || c == 10) filtering = 0;
			else if (c == 127 || c == 8) { if (l) filt[l - 1] = 0; }
			else if (c >= 32 && l < (int)sizeof filt - 1) filt[l] = c, filt[l + 1] = 0;
			build(); continue;
		}
		if (sigmenu) { // j/k pick, Enter sends to the selected process, Esc/q closes
			int kk = seq ? seq : c;
			if (kk == 'j') sig_i = (sig_i + 1) % NSIG_M; else if (kk == 'k') sig_i = (sig_i + NSIG_M - 1) % NSIG_M;
			else if (kk == 13 || kk == 10) { if (sel >= 0 && sel_pid > 0) kill(sel_pid, sigs[sig_i].n); sigmenu = 0; }
			else if (kk == 27 || kk == 'q' || kk == 's') sigmenu = 0;
			continue;
		}
		if (prompt && !seq) {
			if (c == 'y' && sel >= 0 && sel_pid > 0) kill(sel_pid, prompt);
			prompt = 0; continue;
		}
		int k = seq ? seq : c, dh = det ? det_rows(R[B_PROC].h - 2) : 0, rows = MAX(1, R[B_PROC].h - 3 - (dh ? dh + 1 : 0));
		switch (k) {
		case 'q': case 3: return 0;
		case '1': case '2': case '3': case '4': case '5': {
			int bx = k - '1'; conf ^= 1u << bx; prio = HAS(conf, bx) ? bx : prio == bx ? -1 : prio; layout(); if (HAS(shown, B_PROC) && pns != ns - 1) s_proc(), build(); break;
		}
		case 'j': move_sel(sel < 0 ? 0 : sel + 1); break;
		case 'k': move_sel(sel < 0 ? 0 : sel - 1); break;
		case 'd': move_sel(sel < 0 ? 0 : sel + rows); break;
		case 'u': move_sel(sel < 0 ? 0 : sel - rows); break;
		case 'g': move_sel(0); break;
		case 'G': move_sel(ndl - 1); break;
		case 'h': skey = (skey + NK - 1) % NK; build(); break;
		case 'l': skey = (skey + 1) % NK; build(); break;
		case 'r': srev ^= 1; build(); break;
		case 'e': tree = (tree + 1) % 3; cgmode = tree == 2; if (cgmode) { for (int i = 0; i < np; i++) ps[i].cg = cg_of(&ps[i], 0); s_cg(); } else cg_reset(); build(); break; // list → process tree → cgroup tree
		case '/': filtering = 1; break;
		case 's': if (proc_on && sel >= 0 && sel_pid > 0) sigmenu = 1, prompt = 0; break;
		case 't': if (proc_on && sel >= 0 && sel_pid > 0) prompt = SIGTERM; break;
		case 'K': if (proc_on && sel >= 0 && sel_pid > 0) prompt = SIGKILL; break;
		case 27: if (det) det = 0; else sel = -1; prompt = 0; break;
		case 13: case 10: if (sel < 0) break; if (det && det_pid == sel_pid) det = 0; else det = 1, det_pid = sel_pid, det_n = 0, det_due = 1; break;
		}
	}
	return 1;
}
int main(void) {
	if (!isatty(0) || !isatty(1)) { fputs("m: needs a terminal\n", stderr); return 1; }
	hz = sysconf(_SC_CLK_TCK); pagesz = sysconf(_SC_PAGESIZE);
	struct rlimit rl; if (!getrlimit(RLIMIT_NOFILE, &rl)) rl.rlim_cur = rl.rlim_max, setrlimit(RLIMIT_NOFILE, &rl); // one fd per process
	grad_init(); cpu_init(); gpu_init(); if (gpu) avail |= 1 << B_GPU;
	fd_mem = openr("/proc/meminfo"); fd_vm = openr("/proc/vmstat"); fd_psi = openr("/proc/pressure/memory"); fd_net = openr("/proc/net/dev"); fd_dstat = openr("/proc/diskstats"); fd_mounts = openr("/proc/self/mounts");
	disks_scan();
	struct stat hs; if (!stat("/proc/self/net/dev", &hs)) host_netns = hs.st_ino; // the host's network namespace: cgroups in it have no net of their own
	sigset_t ss; sigemptyset(&ss); sigaddset(&ss, SIGWINCH); sigaddset(&ss, SIGTERM); sigaddset(&ss, SIGHUP); sigaddset(&ss, SIGINT);
	sigprocmask(SIG_BLOCK, &ss, 0); int sfd = signalfd(-1, &ss, SFD_CLOEXEC | SFD_NONBLOCK);
	int tfd = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC);
	struct itimerspec it = {{1, 0}, {1, 0}}; timerfd_settime(tfd, 0, &it, 0);
	tcgetattr(0, &tio0); struct termios t = tio0; cfmakeraw(&t); tcsetattr(0, TCSAFLUSH, &t);
	raw("\x1b[?1049h\x1b[?25l\x1b[?2031h", 22); // 2031: the terminal reports dark/light flips
	{ // background color (OSC 11), then DA1: every terminal answers DA1, so its reply ends the wait even without OSC 11
		raw("\x1b]11;?\x1b\\\x1b[c", 11); flush();
		char r[256]; int n = 0, k;
		while (n < (int)sizeof r - 1 && (k = read(0, r + n, sizeof r - 1 - n)) > 0) { n += k; r[n] = 0; char *d = strstr(r, "\x1b[?"); if (d && strchr(d, 'c')) break; }
		r[n] = 0; char *p = strstr(r, "rgb:"); unsigned R, G, B;
		if (p && sscanf(p + 4, "%x/%x/%x", &R, &G, &B) == 3) { // 1-4 hex digits per channel: scale by the red one's width
			int d = strcspn(p + 4, "/"), m = (1 << 4 * MIN(MAX(d, 1), 4)) - 1;
			light = (2 * R + 5 * G + B) * 2 > 8 * (unsigned)m;
		}
	}
	term_size(); sample(); build(); layout(); draw();
	struct pollfd pf[4] = {{0, POLLIN, 0}, {sfd, POLLIN, 0}, {tfd, POLLIN, 0}, {fd_mounts, POLLPRI, 0}};
	for (int run = 1; run;) { // handle everything that's ready, then draw once
		if (poll(pf, 4, -1) < 0) continue;
		if (pf[3].revents & (POLLPRI | POLLERR)) { disks_scan(); s_disks(); layout(); } // sizes now, not a tick later
		if (pf[1].revents & POLLIN) { // drain: a drag queues many SIGWINCH, one redraw covers them
			struct signalfd_siginfo si;
			while (read(sfd, &si, sizeof si) == sizeof si) if (si.ssi_signo != SIGWINCH) run = 0;
			term_size();
		}
		if (pf[2].revents & POLLIN) { u64 x; if (read(tfd, &x, sizeof x) > 0) { sample(); if (proc_on) build(); layout(); } }
		if (pf[0].revents & POLLIN) { // a key-repeat burst in one read, one draw; a sequence cut at the buffer end waits for its rest
			static char b[4096]; static int kn; int n = read(0, b + kn, sizeof b - kn);
			if (n <= 0) run = 0;
			else {
				n += kn; kn = 0;
				if (n == (int)sizeof b) { int s = n - 1; while (s > n - 16 && b[s] != 27) s--; if (b[s] == 27 && !isalpha((unsigned char)b[n - 1]) && b[n - 1] != 126) kn = n - s; }
				if (!key(b, n - kn)) run = 0;
				else memmove(b, b + n - kn, kn);
			}
		}
		if (pf[0].revents & (POLLHUP | POLLERR)) run = 0;
		if (det_due) { det_due = 0; if (det && proc_on) det_record(1); } // once per burst, however many rows were passed
		if (run) draw();
	}
	restore();
	return 0;
}
