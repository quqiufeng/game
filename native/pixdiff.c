/* 像素对比的纯计算内核（Lua 侧走 LuaJIT FFI 调用，见 godot/ffi_native.lua）
 *
 * 为什么要 C：图像统计是「几十万次循环的纯数值」——每像素 3~5 次 byte 读取 + 浮点累加。
 * 在 Lua 里每像素一次 string.byte + 表访问，实测 640x360 要几十毫秒；C 里是 <1ms。
 * 这里不碰任何 Godot 对象（那是引擎内 C++，FFI 摸不到），只吃裸字节指针。
 *
 * 浮点纪律：累加顺序与 Lua 版逐字节一致（行优先、double 累加、不减顺序、不开 -ffast-math），
 * 所以结果与纯 Lua 版完全相等，门禁 golden 不用重掷。
 */

#include <stdint.h>
#include <stddef.h>
#include <math.h>

/* (0.01*255)^2 / (0.03*255)^2 —— 与 pixdiff.lua 的 C1/C2 同值 */
#define C1 6.5025
#define C2 58.5225

/* 全图（或任一矩形）对比统计：
 *   out[0] = mean         (每像素三通道平均绝对差的均值)
 *   out[1] = changed_frac (d > 2 的像素占比)
 *   out[2] = ssim         (8x8 分块的 SSIM 均值)
 *   out[3] = peak         (最大 d；给 0 也行，省不了多少)
 * 输入是 RGBA8（每像素 4 字节），w/h 是整图尺寸，矩形 [x0,x1) x [y0,y1)。
 * 返回 1=ok，0=尺寸非法。
 */
int game_pixdiff_stats(const uint8_t *da, const uint8_t *db, int w, int h,
		int x0, int y0, int x1, int y1, double *out) {
	if (w <= 0 || h <= 0 || !da || !db || !out) {
		return 0;
	}
	if (x0 < 0) x0 = 0;
	if (y0 < 0) y0 = 0;
	if (x1 > w) x1 = w;
	if (y1 > h) y1 = h;
	if (x0 >= x1 || y0 >= y1) {
		return 0;
	}

	double sum = 0.0;
	int changed = 0;
	int peak = 0;
	long n = 0;

	for (int y = y0; y < y1; y++) {
		const uint8_t *ra = da + (size_t)y * (size_t)w * 4;
		const uint8_t *rb = db + (size_t)y * (size_t)w * 4;
		for (int x = x0; x < x1; x++) {
			const size_t i = (size_t)x * 4;
			int d0 = (int)ra[i] - (int)rb[i];
			int d1 = (int)ra[i + 1] - (int)rb[i + 1];
			int d2 = (int)ra[i + 2] - (int)rb[i + 2];
			if (d0 < 0) d0 = -d0;
			if (d1 < 0) d1 = -d1;
			if (d2 < 0) d2 = -d2;
			int d = (d0 + d1 + d2) / 3;
			sum += (double)d;
			if (d > peak) peak = d;
			if (d > 2) changed++;
			n++;
		}
	}

	/* 8x8 分块 SSIM（分块起点 y0/x0 对齐，边界不足一块的余数丢掉 —— 与 Lua 版 for by = y0, y1-bs, bs 一致） */
	const int bs = 8;
	double ssim_sum = 0.0;
	int nb = 0;
	for (int by = y0; by <= y1 - bs; by += bs) {
		for (int bx = x0; bx <= x1 - bs; bx += bs) {
			double m1 = 0.0, m2 = 0.0, s1 = 0.0, s2 = 0.0, s12 = 0.0;
			for (int y = by; y < by + bs; y++) {
				const uint8_t *ra = da + (size_t)y * (size_t)w * 4;
				const uint8_t *rb = db + (size_t)y * (size_t)w * 4;
				for (int x = bx; x < bx + bs; x++) {
					const size_t i = (size_t)x * 4;
					double v1 = 0.299 * (double)ra[i] + 0.587 * (double)ra[i + 1] + 0.114 * (double)ra[i + 2];
					double v2 = 0.299 * (double)rb[i] + 0.587 * (double)rb[i + 1] + 0.114 * (double)rb[i + 2];
					m1 += v1;
					m2 += v2;
					s1 += v1 * v1;
					s2 += v2 * v2;
					s12 += v1 * v2;
				}
			}
			const double cnt = (double)(bs * bs);
			m1 /= cnt;
			m2 /= cnt;
			const double cv = s12 / cnt - m1 * m2;
			const double vv1 = s1 / cnt - m1 * m1;
			const double vv2 = s2 / cnt - m2 * m2;
			ssim_sum += ((2.0 * m1 * m2 + C1) * (2.0 * cv + C2)) /
					((m1 * m1 + m2 * m2 + C1) * (vv1 + vv2 + C2));
			nb++;
		}
	}

	out[0] = sum / (double)(n > 0 ? n : 1);
	out[1] = (double)changed / (double)(n > 0 ? n : 1);
	out[2] = ssim_sum / (double)(nb > 0 ? nb : 1);
	out[3] = (double)peak;
	return 1;
}

/* 0 字节的代价：库里带一个版本号，Lua 侧拿它确认 .so 和头文件版本对得上（换 ABI 时改它） */
int game_native_version(void) { return 4; }  /* 2: slice.c 精灵表切片；3: vidsprite.c 视频→精灵表；4: 内容分带切格 game_slice_cells */
