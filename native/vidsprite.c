/* AI 视频 → 精灵表 的 C 内核（Lua 侧走 LuaJIT FFI，见 godot/ffi_native.lua / tools/vid2sprite.lua）
 *
 * 为什么在 C：一帧 960x960 = 0.9M 像素，97 帧逐像素抠绿幕 + 缩放 + 相邻帧差剖面，
 * 在 Lua 里每像素一次 byte 要十几秒；C 里 ~1s。
 * PNG 编解码走系统 libpng（png_image 简化 API），不碰任何 Godot 对象。
 *
 * 一条 game_vid2sprite() 做完全部纯数值的活（design.md §12.15.10）：
 *   读 frames_dir 里所有 PNG（按文件名排序）→ 判四角是否绿幕 → 抠幕 alpha
 *   → 缩到 cell（box 平均、alpha 预乘）→ 脚底行对齐到统一基线
 *   → 相邻帧差剖面 → 找最长动作段 → 段内等距挑 N 帧（相邻差 < min_diff 就左右挪）
 *   → 写 <name>_k.png / sheet.png / manifest.json
 * 数值纪律：不开 -ffast-math、不 rand、不读时间 —— 同输入 → 同字节。
 * 注意：meta.json 由 Lua 侧写（要 os.time()，C 里不许读时间）。
 */

#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <dirent.h>
#include <math.h>

#include <png.h>

#define MAXPIX 64
#define MAXCELLS 4096

static int cmp_str(const void *a, const void *b) {
	return strcmp(*(const char *const *)a, *(const char *const *)b);
}

/* ---------- PNG 读写（libpng 1.6 简化 API） ---------- */

static uint8_t *load_png_rgba(const char *path, int *w, int *h) {
	png_image img;
	memset(&img, 0, sizeof(img));
	img.version = PNG_IMAGE_VERSION;
	if (!png_image_begin_read_from_file(&img, path)) return NULL;
	img.format = PNG_FORMAT_RGBA;
	uint8_t *buf = (uint8_t *)malloc(PNG_IMAGE_SIZE(img));
	if (!buf) return NULL;
	if (!png_image_finish_read(&img, NULL, buf, 0, NULL)) {
		free(buf);
		return NULL;
	}
	*w = (int)img.width;
	*h = (int)img.height;
	return buf;
}

static int write_png_rgba(const char *path, const uint8_t *buf, int w, int h) {
	png_image img;
	memset(&img, 0, sizeof(img));
	img.version = PNG_IMAGE_VERSION;
	img.width = (png_uint_32)w;
	img.height = (png_uint_32)h;
	img.format = PNG_FORMAT_RGBA;
	return png_image_write_to_file(&img, path, 0, buf, 0, NULL) ? 1 : 0;
}

/* ---------- 绿幕抠像（key=G-max(R,B)，边缘 40 级软过渡 + 去绿边） ---------- */

static void key_green(uint8_t *p, size_t n) {
	for (size_t i = 0; i < n; i++) {
		uint8_t *q = p + i * 4;
		int r = q[0], g = q[1], b = q[2];
		int rb = r > b ? r : b;
		int key = g - rb;
		int a = (40 - key) * 255 / 40;
		if (a < 0) a = 0;
		if (a > 255) a = 255;
		if (g > rb) {
			int ng = rb + 20;
			q[1] = (uint8_t)(ng > 255 ? 255 : ng);
		}
		q[3] = (uint8_t)a;
	}
}

static int corners_are_green(const uint8_t *src, int w, int h) {
	const int xs[4] = {0, w - 1, 0, w - 1};
	const int ys[4] = {0, 0, h - 1, h - 1};
	double r = 0, g = 0, b = 0;
	for (int k = 0; k < 4; k++) {
		const uint8_t *q = src + ((size_t)ys[k] * w + xs[k]) * 4;
		r += q[0];
		g += q[1];
		b += q[2];
	}
	r /= 4; g /= 4; b /= 4;
	double rb = r > b ? r : b;
	return g - rb > 30.0;
}

/* ---------- 缩放：box 平均（alpha 预乘，避免描边渗色） ---------- */

static void box_resize(const uint8_t *src, int sw, int sh, uint8_t *dst, int dw, int dh) {
	memset(dst, 0, (size_t)dw * dh * 4);
	for (int dy = 0; dy < dh; dy++) {
		int y0 = (int)((int64_t)dy * sh / dh);
		int y1 = (int)((int64_t)(dy + 1) * sh / dh);
		if (y1 <= y0) y1 = y0 + 1;
		if (y1 > sh) y1 = sh;
		for (int dx = 0; dx < dw; dx++) {
			int x0 = (int)((int64_t)dx * sw / dw);
			int x1 = (int)((int64_t)(dx + 1) * sw / dw);
			if (x1 <= x0) x1 = x0 + 1;
			if (x1 > sw) x1 = sw;
			double wsum = 0.0, r = 0.0, g = 0.0, b = 0.0, a = 0.0;
			int n = 0;
			for (int y = y0; y < y1; y++) {
				const uint8_t *row = src + (size_t)y * sw * 4;
				for (int x = x0; x < x1; x++) {
					const uint8_t *q = row + (size_t)x * 4;
					double al = q[3] / 255.0;
					wsum += al;
					r += al * q[0];
					g += al * q[1];
					b += al * q[2];
					a += q[3];
					n++;
				}
			}
			uint8_t *d = dst + ((size_t)dy * dw + dx) * 4;
			if (n == 0 || wsum <= 1e-9) {
				d[0] = d[1] = d[2] = d[3] = 0;
				continue;
			}
			d[0] = (uint8_t)(r / wsum + 0.5);
			d[1] = (uint8_t)(g / wsum + 0.5);
			d[2] = (uint8_t)(b / wsum + 0.5);
			d[3] = (uint8_t)(a / n + 0.5);
		}
	}
}

/* ---------- 小工具 ---------- */

static int foot_row(const uint8_t *cell, int cw, int ch) {
	for (int y = ch - 1; y >= 0; y--) {
		const uint8_t *row = cell + (size_t)y * cw * 4;
		for (int x = 0; x < cw; x++)
			if (row[(size_t)x * 4 + 3] > 8) return y;
	}
	return -1;
}

static void shift_v(const uint8_t *src, uint8_t *dst, int cw, int ch, int dy) {
	memset(dst, 0, (size_t)cw * ch * 4);
	if (dy >= 0) {
		if (dy >= ch) return;
		memcpy(dst + (size_t)dy * cw * 4, src, (size_t)(ch - dy) * cw * 4);
	} else {
		int up = -dy;
		if (up >= ch) return;
		memcpy(dst, src + (size_t)up * cw * 4, (size_t)(ch - up) * cw * 4);
	}
}

static double cell_diff(const uint8_t *a, const uint8_t *b, int cw, int ch) {
	size_t n = (size_t)cw * ch * 4;
	double s = 0.0;
	for (size_t i = 0; i < n; i++) {
		int d = (int)a[i] - (int)b[i];
		s += d < 0 ? -d : d;
	}
	return s / (double)n;
}

/* 动作段：返回闭区间 [a,b]（帧号）；diffs[i] = 帧 i→i+1 的差 */
static void pick_segment(const double *diffs, int nd, double thresh, int *oa, int *ob) {
	int best_s = 0, best_e = -1;
	int cur_s = -1, cur_e = -1, gap = 0;
	for (int i = 0; i < nd; i++) {
		if (diffs[i] >= thresh) {
			if (cur_s < 0) {
				cur_s = i;
				cur_e = i;
			} else {
				cur_e = i;
				gap = 0;
			}
		} else if (cur_s >= 0) {
			gap++;
			if (gap > 3) {
				if (cur_e - cur_s > best_e - best_s) {
					best_s = cur_s;
					best_e = cur_e;
				}
				cur_s = -1;
				gap = 0;
			}
		}
	}
	if (cur_s >= 0 && cur_e - cur_s > best_e - best_s) {
		best_s = cur_s;
		best_e = cur_e;
	}
	if (best_e < best_s) {
		*oa = 0;
		*ob = nd;
		return;
	}
	*oa = best_s;
	*ob = best_e + 1;
}

static int json_escape(const char *s, char *out, int cap) {
	int n = 0;
	for (; *s && n < cap - 2; s++) {
		if (*s == '"' || *s == '\\') {
			if (n < cap - 3) out[n++] = '\\';
		}
		out[n++] = *s;
	}
	out[n] = 0;
	return n;
}

/* ---------- 主入口 ----------
 * frames_dir : 装着全帧 PNG 的目录（文件名排序即帧序）
 * out_dir    : 产物目录（帧 PNG / sheet.png / manifest.json）
 * name       : 帧名前缀（<name>_k.png）；也是 manifest.name
 * want/cw/ch/cols/rows/min_diff/seg_thresh/pad ：见 tools/vid2sprite.lua
 * out_i      : [0]=nframes [1]=seg_a [2]=seg_b [3]=npicks [4..4+npicks-1]=picks
 * out_d      : [0]=min_adj_diff [1]=keyed(0/1)
 * 返回 0=ok，非 0=失败（1 目录/帧读不了，2 全空帧，3 帧数不够，4 写文件失败）
 */
int game_vid2sprite(const char *frames_dir, const char *out_dir, const char *name,
		int want, int cw, int ch, int cols, int rows,
		double min_diff, double seg_thresh, int pad,
		int *out_i, double *out_d) {
	if (!frames_dir || !out_dir || !name || !out_i || !out_d) return 4;
	if (want <= 0 || cw <= 0 || ch <= 0 || want > MAXPIX) return 4;

	/* 1) 列目录里的 PNG（按名排序） */
	DIR *dp = opendir(frames_dir);
	if (!dp) return 1;
	char *names[MAXCELLS];
	int nn = 0;
	struct dirent *de;
	while ((de = readdir(dp)) != NULL && nn < MAXCELLS) {
		size_t l = strlen(de->d_name);
		if (l > 4 && strcmp(de->d_name + l - 4, ".png") == 0) {
			char *p = (char *)malloc(l + 1);
			if (!p) break;
			memcpy(p, de->d_name, l + 1);
			names[nn++] = p;
		}
	}
	closedir(dp);
	if (nn < 4) {
		for (int i = 0; i < nn; i++) free(names[i]);
		return (nn == 0) ? 1 : 3;
	}
	qsort(names, (size_t)nn, sizeof(char *), cmp_str);

	/* 2) 逐帧：读 → 判绿幕 → 抠幕 → 缩到 cell → 存 cells[]（小图，97*96*96*4 = 3.5MB） */
	size_t cellsz = (size_t)cw * ch * 4;
	uint8_t *cells = (uint8_t *)malloc(cellsz * nn);
	if (!cells) {
		for (int i = 0; i < nn; i++) free(names[i]);
		return 4;
	}
	int *feet = (int *)malloc(sizeof(int) * nn);
	int keyed = -1;
	int sw = 0, sh = 0;
	for (int i = 0; i < nn; i++) {
		char path[4096];
		snprintf(path, sizeof(path), "%s/%s", frames_dir, names[i]);
		int w = 0, h = 0;
		uint8_t *full = load_png_rgba(path, &w, &h);
		if (!full) {
			free(cells); free(feet);
			for (int k = 0; k < nn; k++) free(names[k]);
			return 1;
		}
		sw = w; sh = h;
		if (keyed < 0) keyed = corners_are_green(full, w, h) ? 1 : 0;
		if (keyed) key_green(full, (size_t)w * h);
		box_resize(full, w, h, cells + cellsz * i, cw, ch);
		free(full);
		feet[i] = foot_row(cells + cellsz * i, cw, ch);
	}

	/* 3) 脚底对齐：统一基线 = 最低脚底（cell 坐标）+ 缩放后的 pad */
	int maxfoot = -1;
	for (int i = 0; i < nn; i++)
		if (feet[i] > maxfoot) maxfoot = feet[i];
	if (maxfoot < 0) {
		free(cells); free(feet);
		for (int k = 0; k < nn; k++) free(names[k]);
		return 2;
	}
	int padc = (int)((double)pad * ch / (double)sh + 0.5);
	int base = maxfoot + padc;
	if (base > ch - 1) base = ch - 1;
	if (base < 0) base = 0;
	uint8_t *tmp = (uint8_t *)malloc(cellsz);
	if (!tmp) {
		free(cells); free(feet);
		for (int k = 0; k < nn; k++) free(names[k]);
		return 4;
	}
	for (int i = 0; i < nn; i++) {
		if (feet[i] < 0 || feet[i] == base) continue;
		uint8_t *c = cells + cellsz * i;
		shift_v(c, tmp, cw, ch, base - feet[i]);
		memcpy(c, tmp, cellsz);
	}
	free(tmp);

	/* 4) 相邻帧差剖面 → 动作段 */
	double diffs[MAXCELLS];
	for (int i = 0; i + 1 < nn; i++)
		diffs[i] = cell_diff(cells + cellsz * i, cells + cellsz * (i + 1), cw, ch);
	int a = 0, b = 0;
	pick_segment(diffs, nn - 1, seg_thresh, &a, &b);
	int L = b - a + 1;
	if (L < want) {
		a = 0;
		b = nn - 1;
		L = nn;
	}
	if (L < want) {
		free(cells); free(feet);
		for (int k = 0; k < nn; k++) free(names[k]);
		return 3;
	}

	/* 5) 段内挑 N 帧：等距目标，若相邻差 < min_diff 就左右挪到第一个达标帧 */
	int picks[MAXPIX];
	picks[0] = a;
	for (int k = 1; k < want; k++) {
		int prev = picks[k - 1];
		int rem = want - 1 - k;
		int hi = b - rem;
		int target = a + (int)llround((double)k * (L - 1) / (double)(want - 1));
		if (target < prev + 1) target = prev + 1;
		if (target > hi) target = hi;
		int best = -1;
		for (int s = 0; s <= 5 && best < 0; s++) {
			int t[2] = {target + s, target - s};
			for (int q = 0; q < 2; q++) {
				int idx = t[q];
				if (q == 1 && s == 0) continue;
				if (idx <= prev || idx > hi) continue;
				if (cell_diff(cells + cellsz * prev, cells + cellsz * idx, cw, ch) >= min_diff) {
					best = idx;
					break;
				}
			}
		}
		if (best < 0) {
			double bd = -1.0;
			for (int idx = prev + 1; idx <= hi; idx++) {
				double d = cell_diff(cells + cellsz * prev, cells + cellsz * idx, cw, ch);
				if (d > bd) { bd = d; best = idx; }
			}
		}
		picks[k] = best;
	}
	double minadj = 1e18;
	for (int k = 1; k < want; k++) {
		double d = cell_diff(cells + cellsz * picks[k - 1], cells + cellsz * picks[k], cw, ch);
		if (d < minadj) minadj = d;
	}
	if (minadj > 1e17) minadj = 0.0;

	/* 6) 写帧 PNG + sheet.png + manifest.json */
	FILE *mf = NULL;
	char mpath[4096];
	snprintf(mpath, sizeof(mpath), "%s/manifest.json", out_dir);
	mf = fopen(mpath, "wb");
	if (!mf) {
		free(cells); free(feet);
		for (int k = 0; k < nn; k++) free(names[k]);
		return 4;
	}
	fprintf(mf, "{\"name\":\"%s\",\"grid\":[%d,%d],\"cell\":[%d,%d],\"frame_count\":%d,"
		"\"bg_thresh\":0,\"bottom_pad\":%d,\"scale\":%.6f,\"frames\":[",
		name, cols, rows, cw, ch, want, pad, (double)cw / (double)sw);

	int sheet_w = cw * cols, sheet_h = ch * rows;
	uint8_t *sheet = (uint8_t *)calloc((size_t)sheet_w * sheet_h * 4, 1);
	if (!sheet) { fclose(mf); free(cells); free(feet); for (int k = 0; k < nn; k++) free(names[k]); return 4; }

	int rc = 0;
	for (int k = 0; k < want; k++) {
		const uint8_t *c = cells + cellsz * picks[k];
		char fn[256];
		snprintf(fn, sizeof(fn), "%s_%d.png", name, k);
		char fpath[4096];
		snprintf(fpath, sizeof(fpath), "%s/%s", out_dir, fn);
		if (!write_png_rgba(fpath, c, cw, ch)) { rc = 4; break; }

		int bx0 = cw, by0 = ch, bx1 = -1, by1 = -1, op = 0;
		for (int y = 0; y < ch; y++) {
			const uint8_t *row = c + (size_t)y * cw * 4;
			for (int x = 0; x < cw; x++) {
				if (row[(size_t)x * 4 + 3] > 8) {
					if (x < bx0) bx0 = x;
					if (x > bx1) bx1 = x;
					if (y < by0) by0 = y;
					if (y > by1) by1 = y;
					op++;
				}
			}
		}
		fprintf(mf, "%s{\"file\":\"%s\",\"src_frame\":%d,\"bbox\":[%d,%d,%d,%d],\"opaque\":%d}",
			k ? "," : "", fn, picks[k], bx0, by0, bx1, by1, op);

		/* 贴进 sheet */
		int gx = (k % cols) * cw, gy = (k / cols) * ch;
		for (int y = 0; y < ch && gy + y < sheet_h; y++)
			memcpy(sheet + ((size_t)(gy + y) * sheet_w + gx) * 4,
				c + (size_t)y * cw * 4, (size_t)cw * 4);
	}

	char spath[4096];
	snprintf(spath, sizeof(spath), "%s/sheet.png", out_dir);
	if (rc == 0 && !write_png_rgba(spath, sheet, sheet_w, sheet_h)) rc = 4;
	if (rc == 0) {
		char esc_dir[4096], esc_sheet[4096];
		char sheet_rel[4096];
		snprintf(sheet_rel, sizeof(sheet_rel), "%s/sheet.png", out_dir);
		json_escape(out_dir, esc_dir, (int)sizeof(esc_dir));
		json_escape(sheet_rel, esc_sheet, (int)sizeof(esc_sheet));
		fprintf(mf, "],\"sheet\":\"%s\",\"sheet_size\":[%d,%d],\"dir\":\"%s\"}\n",
			esc_sheet, sheet_w, sheet_h, esc_dir);
	}
	fclose(mf);
	free(sheet);
	free(cells);
	free(feet);
	for (int k = 0; k < nn; k++) free(names[k]);
	if (rc != 0) return rc;

	out_i[0] = nn;
	out_i[1] = a;
	out_i[2] = b;
	out_i[3] = want;
	for (int k = 0; k < want; k++) out_i[4 + k] = picks[k];
	out_d[0] = minadj;
	out_d[1] = (double)keyed;
	return 0;
}
