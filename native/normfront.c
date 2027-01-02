/* 正面走帧集归一化内核（Lua 侧走 LuaJIT FFI，见 godot/ffi_native.lua / tools/norm_front.lua）
 *
 * 为什么 C：16 帧 × 每帧预乘 + Lanczos-3 缩放 + 反预乘 + 贴画布 = 上百万次浮点卷积，
 * 在 Lua 里逐像素做要好几秒；C 里几十毫秒。PNG 编解码用系统 libpng（png_image 简化 API），
 * 不碰任何 Godot 对象。
 *
 * 两步：
 *   1. game_norm_scan(path, thresh, out[6])         —— 读 PNG → alpha>thresh 的包围盒（含宽高）
 *   2. game_norm_frame(in, out, k, cw, ch, foot, o) —— 裁包围盒 → 预乘 → 缩放 → 反预乘
 *                                                      → 水平居中、脚底行贴 foot → 写 PNG
 * 数值纪律：不开 -ffast-math，不 rand，不读时间；同输入 → 同字节。
 */
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include <png.h>

/* ---------- PNG 读写（libpng 1.6 简化 API） ---------- */
static uint8_t *load_png_rgba(const char *path, int *w, int *h) {
	png_image img;
	memset(&img, 0, sizeof(img));
	img.version = PNG_IMAGE_VERSION;
	if (!png_image_begin_read_from_file(&img, path)) return NULL;
	img.format = PNG_FORMAT_RGBA;
	size_t n = (size_t)PNG_IMAGE_SIZE(img);
	uint8_t *buf = (uint8_t *)malloc(n ? n : 1);
	if (!buf) { png_image_free(&img); return NULL; }
	if (!png_image_finish_read(&img, NULL, buf, 0, NULL)) {
		free(buf); png_image_free(&img); return NULL;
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

/* ---------- Lanczos-3 重采样（Pillow LANCZOS 同族：缩小时按 1/scale 加宽支集） ---------- */
static double lz3(double x) {
	if (x < 0.0) x = -x;
	if (x < 1e-12) return 1.0;
	if (x >= 3.0) return 0.0;
	const double pi = 3.14159265358979323846;
	double px = pi * x;
	return (sin(px) / px) * (sin(px / 3.0) / (px / 3.0));
}

/* 1D 权重表：算好一组 (start, count, weights) 供逐通道累加 */
typedef struct {
	int start, count;
	double *w;      /* 归一化后的权重，sum = 1 */
} Tap;

static int build_taps(int in_n, int out_n, Tap *taps) {
	double ratio = (double)in_n / (double)out_n;
	double scale = ratio > 1.0 ? ratio : 1.0;   /* 缩小才加宽支集（antialias） */
	double support = 3.0 * scale;
	double ss = 1.0 / scale;
	double *buf = (double *)malloc((size_t)out_n * (size_t)(ceil(support) * 2 + 4) * sizeof(double));
	if (!buf) return 0;
	int stride = (int)ceil(support) * 2 + 4;
	for (int i = 0; i < out_n; i++) {
		double center = (i + 0.5) * ratio;
		int xmin = (int)floor(center - support + 0.5);
		int xmax = (int)ceil(center + support - 0.5);
		if (xmin < 0) xmin = 0;
		if (xmax > in_n) xmax = in_n;
		if (xmax <= xmin) { xmin = i < in_n ? i : in_n - 1; xmax = xmin + 1; }
		double *w = buf + (size_t)i * stride;
		double sum = 0.0;
		for (int x = xmin; x < xmax; x++) {
			double v = lz3((x + 0.5 - center) * ss);
			w[x - xmin] = v;
			sum += v;
		}
		if (sum == 0.0) {           /* 极端退化：退成最近邻 */
			int x = (int)center;
			if (x < 0) x = 0;
			if (x >= in_n) x = in_n - 1;
			xmin = x; xmax = x + 1;
			w[0] = 1.0;
		} else {
			for (int x = 0; x < xmax - xmin; x++) w[x] /= sum;
		}
		taps[i].start = xmin;
		taps[i].count = xmax - xmin;
		taps[i].w = w;
	}
	/* 权重缓冲交给调用方 free（taps[i].w 都指向同一块） */
	return 1;
}

/* 预乘 (diff 累加在 float) 后的 RGBA 缩放到 dw x dh；src 是 sw*sh*4 的「已预乘」RGBA8 */
static int resample_premul(const uint8_t *src, int sw, int sh, int dw, int dh, uint8_t *dst) {
	Tap *tx = (Tap *)calloc((size_t)dw, sizeof(Tap));
	Tap *ty = (Tap *)calloc((size_t)dh, sizeof(Tap));
	if (!tx || !ty) { free(tx); free(ty); return 0; }
	int ok = 0;
	double *tmp = NULL;
	if (!build_taps(sw, dw, tx) || !build_taps(sh, dh, ty)) goto done;
	/* 水平：sw,sh → dw,sh（4 通道，double 暂存） */
	tmp = (double *)malloc((size_t)dw * (size_t)sh * 4 * sizeof(double));
	if (!tmp) goto done;
	for (int y = 0; y < sh; y++) {
		const uint8_t *row = src + (size_t)y * sw * 4;
		double *o = tmp + (size_t)y * dw * 4;
		for (int x = 0; x < dw; x++) {
			const Tap *t = &tx[x];
			double a0 = 0, a1 = 0, a2 = 0, a3 = 0;
			for (int k = 0; k < t->count; k++) {
				const uint8_t *p = row + (size_t)(t->start + k) * 4;
				double w = t->w[k];
				a0 += w * p[0]; a1 += w * p[1]; a2 += w * p[2]; a3 += w * p[3];
			}
			o[x * 4 + 0] = a0; o[x * 4 + 1] = a1; o[x * 4 + 2] = a2; o[x * 4 + 3] = a3;
		}
	}
	/* 垂直：dw,sh → dw,dh，四舍五入到 uint8 */
	for (int y = 0; y < dh; y++) {
		const Tap *t = &ty[y];
		uint8_t *o = dst + (size_t)y * dw * 4;
		for (int x = 0; x < dw; x++) {
			double a0 = 0, a1 = 0, a2 = 0, a3 = 0;
			for (int k = 0; k < t->count; k++) {
				const double *p = tmp + ((size_t)(t->start + k) * dw + x) * 4;
				double w = t->w[k];
				a0 += w * p[0]; a1 += w * p[1]; a2 += w * p[2]; a3 += w * p[3];
			}
			double v[4] = { a0, a1, a2, a3 };
			for (int c = 0; c < 4; c++) {
				double q = v[c] + 0.5;
				if (q < 0.0) q = 0.0;
				if (q > 255.0) q = 255.0;
				o[x * 4 + c] = (uint8_t)q;
			}
		}
	}
	ok = 1;
done:
	if (tmp) free(tmp);
	if (tx && tx[0].w) free(tx[0].w);   /* build_taps 的所有 w 都在一块里 */
	if (ty && ty[0].w) free(ty[0].w);
	free(tx); free(ty);
	return ok;
}

/* 读 PNG → alpha > thresh 的包围盒。out[0]=w, out[1]=h, out[2..5]=x0,y0,x1,y1（**闭区间**）。
 * 返回 1=ok，0=读不了/空图。 */
int game_norm_scan(const char *path, int thresh, int *out) {
	if (!path || !out) return 0;
	int w = 0, h = 0;
	uint8_t *buf = load_png_rgba(path, &w, &h);
	if (!buf) return 0;
	int x0 = w, y0 = h, x1 = -1, y1 = -1;
	for (int y = 0; y < h; y++) {
		const uint8_t *row = buf + (size_t)y * w * 4;
		for (int x = 0; x < w; x++) {
			if ((int)row[(size_t)x * 4 + 3] > thresh) {
				if (x < x0) x0 = x;
				if (x > x1) x1 = x;
				if (y < y0) y0 = y;
				if (y > y1) y1 = y;
			}
		}
	}
	free(buf);
	if (x1 < x0) return 0;
	out[0] = w; out[1] = h;
	out[2] = x0; out[3] = y0; out[4] = x1; out[5] = y1;
	return 1;
}

/* 一帧：裁包围盒 → 预乘 → Lanczos-3 缩到 round(bw*k) x round(bh*k) → 反预乘
 * → 贴 cw x ch 透明画布（水平居中、脚底行 = foot_row）→ 写 out_path。
 * o[0..3] = 画布上 alpha>8 的包围盒（闭区间），o[4] = 不透明像素数（alpha>8）。
 * 返回 1=ok，0=失败。 */
int game_norm_frame(const char *in_path, const char *out_path, double k,
		int cw, int ch, int foot_row, int *o) {
	if (!in_path || !out_path || !o || k <= 0.0 || cw <= 0 || ch <= 0) return 0;
	int w = 0, h = 0;
	uint8_t *src = load_png_rgba(in_path, &w, &h);
	if (!src) return 0;
	int x0 = w, y0 = h, x1 = -1, y1 = -1;
	for (int y = 0; y < h; y++) {
		const uint8_t *row = src + (size_t)y * w * 4;
		for (int x = 0; x < w; x++) {
			if ((int)row[(size_t)x * 4 + 3] > 8) {
				if (x < x0) x0 = x;
				if (x > x1) x1 = x;
				if (y < y0) y0 = y;
				if (y > y1) y1 = y;
			}
		}
	}
	if (x1 < x0) { free(src); return 0; }
	int bw = x1 - x0 + 1, bh = y1 - y0 + 1;
	int nw = (int)((double)bw * k + 0.5), nh = (int)((double)bh * k + 0.5);
	if (nw < 1) nw = 1;
	if (nh < 1) nh = 1;

	/* 裁 + 预乘（与 Python 版一致：RGB*alpha/255 截断成 uint8） */
	uint8_t *crop = (uint8_t *)malloc((size_t)bw * bh * 4);
	uint8_t *scaled = (uint8_t *)malloc((size_t)nw * nh * 4);
	uint8_t *canvas = (uint8_t *)calloc((size_t)cw * ch * 4, 1);
	int rc = 0;
	if (!crop || !scaled || !canvas) goto done;
	for (int y = 0; y < bh; y++) {
		for (int x = 0; x < bw; x++) {
			const uint8_t *s = src + ((size_t)(y0 + y) * w + (x0 + x)) * 4;
			uint8_t *d = crop + ((size_t)y * bw + x) * 4;
			int a = s[3];
			d[0] = (uint8_t)((int)s[0] * a / 255);
			d[1] = (uint8_t)((int)s[1] * a / 255);
			d[2] = (uint8_t)((int)s[2] * a / 255);
			d[3] = (uint8_t)a;
		}
	}
	if (nw == bw && nh == bh) {
		/* k≈1（已归一化过）：不重采样，直接拷 —— 重采样一次会糊一点，
		 * 重复跑 norm_front 就会越跑越软（幂等性靠这条） */
		memcpy(scaled, crop, (size_t)bw * bh * 4);
	} else if (!resample_premul(crop, bw, bh, nw, nh, scaled)) goto done;

	/* 反预乘：rgb = pm*255/alpha（alpha==0 处保持 0） */
	for (size_t i = 0; i < (size_t)nw * nh; i++) {
		uint8_t *p = scaled + i * 4;
		int a = p[3];
		if (a > 0) {
			for (int c = 0; c < 3; c++) {
				int v = (int)p[c] * 255 / a;
				p[c] = (uint8_t)(v > 255 ? 255 : v);
			}
		} else { p[0] = p[1] = p[2] = 0; }
	}
	/* 贴画布：水平居中，脚底（缩放后图底行 = nh-1）落在 foot_row */
	int px = (cw - nw) / 2;
	int py = foot_row - (nh - 1);
	for (int y = 0; y < nh; y++) {
		int cy = py + y;
		if (cy < 0 || cy >= ch) continue;
		int xs = px < 0 ? -px : 0;
		int xe = (px + nw > cw) ? (cw - px) : nw;
		if (xe <= xs) continue;
		memcpy(canvas + ((size_t)cy * cw + px + xs) * 4,
		       scaled + ((size_t)y * nw + xs) * 4, (size_t)(xe - xs) * 4);
	}
	if (!write_png_rgba(out_path, canvas, cw, ch)) goto done;
	/* 画布上的包围盒 + 不透明数 */
	int bx0 = cw, by0 = ch, bx1 = -1, by1 = -1, n = 0;
	for (int y = 0; y < ch; y++) {
		const uint8_t *row = canvas + (size_t)y * cw * 4;
		for (int x = 0; x < cw; x++) {
			if ((int)row[(size_t)x * 4 + 3] > 8) {
				if (x < bx0) bx0 = x;
				if (x > bx1) bx1 = x;
				if (y < by0) by0 = y;
				if (y > by1) by1 = y;
				n++;
			}
		}
	}
	if (n == 0) goto done;
	o[0] = bx0; o[1] = by0; o[2] = bx1; o[3] = by1; o[4] = n;
	rc = 1;
done:
	free(src); free(crop); free(scaled); free(canvas);
	return rc;
}
