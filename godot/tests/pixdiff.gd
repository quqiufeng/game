extends SceneTree
# 两图对比 → 一行 PIXDIFF {json}（mean/peak/changed_frac/ssim/phash/roi）。
#   phash: dHash 9x8 灰度 → 64 bit → hex 串（hamming 距离由 gate.lua 算）
#   roi  : 关键区域各自算一份 ssim/changed_frac（HUD 带 = 顶部 40px；棋盘 = 余下）
# 用法：A=x.png B=y.png godot --headless --path godot --script res://tests/pixdiff.gd
func _initialize() -> void:
	var pa := OS.get_environment("A")
	var pb := OS.get_environment("B")
	var ia := Image.load_from_file(pa)
	var ib := Image.load_from_file(pb)
	if ia == null or ib == null:
		print("PIXDIFF_ERR 打开失败 %s / %s" % [pa, pb])
		quit(2)
		return
	if ia.get_width() != ib.get_width() or ia.get_height() != ib.get_height():
		print("PIXDIFF_ERR 尺寸不同 %dx%d vs %dx%d" % [ia.get_width(), ia.get_height(), ib.get_width(), ib.get_height()])
		quit(2)
		return
	ia.convert(Image.FORMAT_RGBA8)
	ib.convert(Image.FORMAT_RGBA8)
	var w := ia.get_width()
	var h := ia.get_height()
	var da := ia.get_data()
	var db := ib.get_data()
	var total := w * h
	var sum := 0.0
	var peak := 0
	var changed := 0
	# 逐像素（每 4 字节 RGBA）算平均绝对差 + 变化像素占比
	for i in range(0, da.size(), 4):
		var d: int = abs(int(da[i]) - int(db[i])) + abs(int(da[i + 1]) - int(db[i + 1])) + abs(int(da[i + 2]) - int(db[i + 2]))
		d = d / 3
		sum += float(d)
		if d > peak:
			peak = d
		if d > 2:
			changed += 1
	# SSIM（8x8 分块平均，灰度=luma）
	var bs := 8
	var ssim_sum := 0.0
	var nblocks := 0
	var C1 := 6.5025    # (0.01*255)^2
	var C2 := 58.5225   # (0.03*255)^2
	for by in range(0, h - bs + 1, bs):
		for bx in range(0, w - bs + 1, bs):
			var n := float(bs * bs)
			var m1 := 0.0
			var m2 := 0.0
			var s1 := 0.0
			var s2 := 0.0
			var s12 := 0.0
			for y in range(by, by + bs):
				for x in range(bx, bx + bs):
					var idx: int = (y * w + x) * 4
					var v1 := 0.299 * da[idx] + 0.587 * da[idx + 1] + 0.114 * da[idx + 2]
					var v2 := 0.299 * db[idx] + 0.587 * db[idx + 1] + 0.114 * db[idx + 2]
					m1 += v1
					m2 += v2
					s1 += v1 * v1
					s2 += v2 * v2
					s12 += v1 * v2
			m1 /= n
			m2 /= n
			var v1v := s1 / n - m1 * m1
			var v2v := s2 / n - m2 * m2
			var cv := s12 / n - m1 * m2
			var ssim := ((2.0 * m1 * m2 + C1) * (2.0 * cv + C2)) / ((m1 * m1 + m2 * m2 + C1) * (v1v + v2v + C2))
			ssim_sum += ssim
			nblocks += 1
	# dHash：缩到 9x8 灰度，逐行比较相邻像素 → 64 bit（两边各一份，汉明距离在 gate.lua 里算）
	var phash := _dhash(ia)
	var phash_b := _dhash(ib)
	# ROI：HUD 带（顶部 40px）与棋盘各自一份 ssim/changed_frac/mean
	var roi := {
		"hud": _roi(ia, ib, 0, 0, w, 40),
		"board": _roi(ia, ib, 0, 40, w, h),
	}
	var res := {
		"w": w, "h": h,
		"mean": sum / float(total),
		"peak": peak,
		"changed_frac": float(changed) / float(total),
		"ssim": ssim_sum / float(max(1, nblocks)),
		"phash": phash,
		"phash_a": phash,
		"phash_b": phash_b,
		"roi": roi,
	}
	print("PIXDIFF " + JSON.stringify(res))
	quit(0)

func _dhash(img: Image) -> String:
	# 9x8 灰度 → 每行 8 个「右>左」位 → 64 bit → 16 位 hex
	var g := img.duplicate()
	g.resize(9, 8, Image.INTERPOLATE_BILINEAR)
	g.convert(Image.FORMAT_L8)
	var bits := ""
	for y in range(8):
		for x in range(8):
			var a: int = g.get_pixel(x, y).r8
			var b: int = g.get_pixel(x + 1, y).r8
			bits += ("1" if b > a else "0")
	var hexs := ""
	for i in range(0, 64, 4):
		var v := 0
		for k in range(4):
			v = v * 2 + (1 if bits[i + k] == "1" else 0)
		hexs += "0123456789abcdef"[v]
	return hexs

func _roi(ia: Image, ib: Image, x0: int, y0: int, x1: int, y1: int) -> Dictionary:
	# 区域内：changed_frac（|diff|>2）+ mean + 逐像素 SSIM 近似（灰度均值/方差 8x8 块）
	var da := ia.get_data()
	var db := ib.get_data()
	var w := ia.get_width()
	var sum := 0.0
	var changed := 0
	var n := 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var idx: int = (y * w + x) * 4
			var d: int = abs(int(da[idx]) - int(db[idx])) + abs(int(da[idx + 1]) - int(db[idx + 1])) + abs(int(da[idx + 2]) - int(db[idx + 2]))
			d = d / 3
			sum += float(d)
			if d > 2:
				changed += 1
			n += 1
	var C1 := 6.5025
	var C2 := 58.5225
	var ssim_sum := 0.0
	var nb := 0
	var bs := 8
	for by in range(y0, y1 - bs + 1, bs):
		for bx in range(x0, x1 - bs + 1, bs):
			var m1 := 0.0
			var m2 := 0.0
			var s1 := 0.0
			var s2 := 0.0
			var s12 := 0.0
			for y in range(by, by + bs):
				for x in range(bx, bx + bs):
					var idx: int = (y * w + x) * 4
					var v1 := 0.299 * da[idx] + 0.587 * da[idx + 1] + 0.114 * da[idx + 2]
					var v2 := 0.299 * db[idx] + 0.587 * db[idx + 1] + 0.114 * db[idx + 2]
					m1 += v1
					m2 += v2
					s1 += v1 * v1
					s2 += v2 * v2
					s12 += v1 * v2
			var cnt := float(bs * bs)
			m1 /= cnt
			m2 /= cnt
			var cv := s12 / cnt - m1 * m2
			var vv1 := s1 / cnt - m1 * m1
			var vv2 := s2 / cnt - m2 * m2
			ssim_sum += ((2.0 * m1 * m2 + C1) * (2.0 * cv + C2)) / ((m1 * m1 + m2 * m2 + C1) * (vv1 + vv2 + C2))
			nb += 1
	return {
		"mean": sum / float(max(1, n)),
		"changed_frac": float(changed) / float(max(1, n)),
		"ssim": ssim_sum / float(max(1, nb)),
	}
