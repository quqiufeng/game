/* 精灵表切片内核（Lua 侧走 LuaJIT FFI 调用，见 godot/ffi_native.lua）
 *
 * 为什么 C：一张 4x4 的 4096x4096 精灵表 = 16M 像素，逐像素抠白底 + 求包围盒 + 缩放对齐，
 * 在 Lua 里每像素一次 string.byte 要几秒；C 里 60ms 级。
 * 这里不碰任何 Godot 对象（PNG 编解码交给引擎的 Image），只吃 RGBA8 裸字节。
 *
 * 两步（两帧共用同一套参数，角色才不会一帧大、一帧小）：
 *   1. game_slice_bbox(...)   —— 一格的白底抠掉后，非透明像素的包围盒 + 不透明像素数
 *   2. game_slice_frame(...)  —— 按统一 scale 把该格缩进 out_w x out_h，脚底对齐、水平居中
 * 数值纪律：不开 -ffast-math，不 rand，不读时间；同输入 → 同字节。
 */

#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>

/* 「背景」判定：min(r,g,b) >= bg_thresh 当透明（白底图 bg_thresh=238）；
 * 边缘做 16 级软过渡，避免剪影出现锯齿。alpha 原值比判定更不透明时取原值。 */
static inline int bg_alpha(const uint8_t *p, int bg_thresh) {
	int mn = p[0] < p[1] ? (p[0] < p[2] ? p[0] : p[2]) : (p[1] < p[2] ? p[1] : p[2]);
	int lo = bg_thresh - 16;
	if (mn >= bg_thresh) return 0;
	if (mn <= lo) return 255;
	return (int)((bg_thresh - mn) * 255 / (bg_thresh - lo));
}

static void cell_rect(int sw, int sh, int cols, int rows, int idx, int *x0, int *y0, int *cw, int *ch) {
	*cw = sw / cols;
	*ch = sh / rows;
	*x0 = (idx % cols) * *cw;
	*y0 = (idx / cols) * *ch;
}

/* 包围盒：out[0..3] = x0,y0,x1,y1（半开区间，整张图坐标），out[4] = 不透明像素数。
 * 返回 1=ok，0=参数非法 / 这格是空的。 */
int game_slice_bbox(const uint8_t *src, int sw, int sh, int cols, int rows, int idx,
		int bg_thresh, int *out) {
	if (!src || !out || sw <= 0 || sh <= 0 || cols <= 0 || rows <= 0) return 0;
	if (idx < 0 || idx >= cols * rows) return 0;
	int x0, y0, cw, ch;
	cell_rect(sw, sh, cols, rows, idx, &x0, &y0, &cw, &ch);
	int bx0 = sw, by0 = sh, bx1 = -1, by1 = -1, n = 0;
	for (int y = 0; y < ch; y++) {
		const uint8_t *row = src + ((size_t)(y0 + y) * sw + x0) * 4;
		for (int x = 0; x < cw; x++) {
			if (bg_alpha(row + (size_t)x * 4, bg_thresh) > 8) {
				if (x < bx0) bx0 = x;
				if (x > bx1) bx1 = x;
				if (y < by0) by0 = y;
				if (y > by1) by1 = y;
				n++;
			}
		}
	}
	if (n == 0) return 0;
	out[0] = x0 + bx0;
	out[1] = y0 + by0;
	out[2] = x0 + bx1 + 1;
	out[3] = y0 + by1 + 1;
	out[4] = n;
	return 1;
}

/* 把一格按 source 包围盒（bx0,by0,bx1,by1，整张图坐标）缩进 out_w x out_h：
 *   统一 scale（两轴同一个值，别拉伸）→ 脚底贴 out_h - bottom_pad，水平居中。
 * dst 是 out_w*out_h*4 的 RGBA8，调用方预填 0（或这里全填 0）。
 * 采样是双线性（alpha 加权，避免描边渗白）。
 * 返回 1=ok。 */
int game_slice_frame(const uint8_t *src, int sw, int sh, int bg_thresh,
		int bx0, int by0, int bx1, int by1,
		int out_w, int out_h, double scale, int bottom_pad, uint8_t *dst) {
	if (!src || !dst || sw <= 0 || sh <= 0 || out_w <= 0 || out_h <= 0) return 0;
	if (bx1 <= bx0 || by1 <= by0 || scale <= 0.0) return 0;
	for (size_t i = 0; i < (size_t)out_w * out_h * 4; i++) dst[i] = 0;

	int bw = bx1 - bx0, bh = by1 - by0;
	double dw = bw * scale, dh = bh * scale;
	int ox = (int)((out_w - dw) * 0.5 + 0.5);
	int oy = out_h - (int)(dh + 0.5) - bottom_pad;

	/* 只遍历目标包围盒（其余本来就透明） */
	int y_start = oy < 0 ? 0 : oy;
	int y_end = oy + (int)(dh + 0.5);
	if (y_end > out_h) y_end = out_h;
	int x_start = ox < 0 ? 0 : ox;
	int x_end = ox + (int)(dw + 0.5);
	if (x_end > out_w) x_end = out_w;

	for (int y = y_start; y < y_end; y++) {
		double sy = by0 + (y - oy + 0.5) / scale - 0.5;
		int y0i = (int)sy;
		if (y0i < by0) y0i = by0;
		if (y0i > by1 - 1) y0i = by1 - 1;
		int y1i = y0i + 1 > by1 - 1 ? by1 - 1 : y0i + 1;
		double fy = sy - y0i;
		if (fy < 0) fy = 0;
		if (fy > 1) fy = 1;
		for (int x = x_start; x < x_end; x++) {
			double sx = bx0 + (x - ox + 0.5) / scale - 0.5;
			int x0i = (int)sx;
			if (x0i < bx0) x0i = bx0;
			if (x0i > bx1 - 1) x0i = bx1 - 1;
			int x1i = x0i + 1 > bx1 - 1 ? bx1 - 1 : x0i + 1;
			double fx = sx - x0i;
			if (fx < 0) fx = 0;
			if (fx > 1) fx = 1;

			/* 四个源像素 → alpha 加权平均（预乘，避免白边） */
			double wsum = 0.0, r = 0.0, g = 0.0, b = 0.0, a = 0.0;
			for (int k = 0; k < 4; k++) {
				int px = (k & 1) ? x1i : x0i;
				int py = (k & 2) ? y1i : y0i;
				double w = ((k & 1) ? fx : 1.0 - fx) * ((k & 2) ? fy : 1.0 - fy);
				const uint8_t *sp = src + ((size_t)py * sw + px) * 4;
				int al = bg_alpha(sp, bg_thresh);
				if (sp[3] < al) al = sp[3];
				if (al <= 0) continue;
				double aw = w * (al / 255.0);
				wsum += aw;
				r += aw * sp[0];
				g += aw * sp[1];
				b += aw * sp[2];
				a += w * al;
			}
			if (wsum <= 1e-9) continue;
			size_t di = ((size_t)y * out_w + x) * 4;
			dst[di + 0] = (uint8_t)(r / wsum + 0.5);
			dst[di + 1] = (uint8_t)(g / wsum + 0.5);
			dst[di + 2] = (uint8_t)(b / wsum + 0.5);
			dst[di + 3] = (uint8_t)(a + 0.5);
		}
	}
	return 1;
}
