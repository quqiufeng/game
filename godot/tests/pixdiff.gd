extends SceneTree
# 两图对比 → 一行 PIXDIFF {json}（mean/peak/changed_frac/ssim）。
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
	var res := {
		"w": w, "h": h,
		"mean": sum / float(total),
		"peak": peak,
		"changed_frac": float(changed) / float(total),
		"ssim": ssim_sum / float(max(1, nblocks)),
	}
	print("PIXDIFF " + JSON.stringify(res))
	quit(0)
