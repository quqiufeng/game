extends SceneTree
# 缩略图网格：把 --write-movie 出的一堆 frame*.png 等距抽 N 张拼成一张网格图（M6）
# 用法：godot --headless --path godot --script res://tests/thumbs.gd -- <dir> <n> [out.png]
func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() < 1:
		print("THUMBS_ERR 用法: -- <dir> <n> [out.png]")
		quit(2)
		return
	var dir: String = a[0]
	var n: int = int(a[1]) if a.size() > 1 else 12
	var outp: String = a[2] if a.size() > 2 else dir.path_join("thumbs.png")
	# 找 frame*.png（--write-movie 命名：frame00000000.png…）
	var d := DirAccess.open(dir)
	if d == null:
		print("THUMBS_ERR 打不开目录 " + dir)
		quit(2)
		return
	var files: Array = []
	for f in d.get_files():
		if f.begins_with("frame") and f.ends_with(".png"):
			files.append(f)
	files.sort()
	if files.is_empty():
		print("THUMBS_ERR 目录里没有 frame*.png: " + dir)
		quit(3)
		return
	var k: int = min(n, files.size())
	var cols: int = int(ceil(sqrt(float(k))))
	var rows: int = int(ceil(float(k) / float(cols)))
	var first := Image.load_from_file(dir.path_join(files[0]))
	if first == null:
		print("THUMBS_ERR 读不了帧图")
		quit(3)
		return
	var tw := 320
	var th := int(round(float(tw) * float(first.get_height()) / float(first.get_width())))
	var grid := Image.create(cols * tw, rows * th, false, Image.FORMAT_RGBA8)
	grid.fill(Color(0, 0, 0, 1))
	for i in range(k):
		var idx: int = int(round(float(i) * float(files.size() - 1) / float(max(1, k - 1))))
		var img := Image.load_from_file(dir.path_join(files[idx]))
		if img == null:
			continue
		img.convert(Image.FORMAT_RGBA8)
		img.resize(tw, th, Image.INTERPOLATE_BILINEAR)
		var cx: int = (i % cols) * tw
		var cy: int = (i / cols) * th
		grid.blit_rect(img, Rect2i(0, 0, tw, th), Vector2i(cx, cy))
	var err := grid.save_png(outp)
	if err != OK:
		print("THUMBS_ERR save_png 失败 " + outp)
		quit(4)
		return
	print("THUMBS OK %s  frames=%d picked=%d grid=%dx%d (%d x %d cells)" % [outp, files.size(), k, grid.get_width(), grid.get_height(), cols, rows])
	quit(0)
