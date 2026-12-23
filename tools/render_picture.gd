extends SceneTree
## What reaches the wall: both decks, the crossfade, NEXT/PREV and a grid tap,
## the global warp, masks, the image mask, the LED panel and the video link,
## each judged by the pixels that come out of the real Main.
##
##   godot --path <project> --rendering-driver opengl3 --audio-driver Dummy --fixed-fps 60 \
##         --resolution 320x180 --script tools/render_picture.gd [-- --pro [--v1]]
##
## ⚠️ NOT --headless (the headless renderer draws nothing), and with its own
## user:// (APPDATA). Read the last line, not the exit code: on Windows the GL
## window can crash while closing, after every check has run.
## Uses the demo clips. The effects have their own check: tools/render_effects.gd.

const FeaturesS := preload("res://core/features.gd")
const LED_PORT := 4048
const LINK_PORT := 49531

var _fails := 0
var _checks := 0
var _main: Node


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	_fails += 0 if cond else 1
	print("%s  %s%s" % ["ok  " if cond else "FAIL", what, "  — " + detail if detail != "" else ""])


func _draw(n: int) -> void:
	for i in n:
		await RenderingServer.frame_post_draw


func _shot(vp: SubViewport) -> Image:
	await _draw(3)
	await RenderingServer.frame_post_draw   # nothing may run between this and the read
	var img := vp.get_texture().get_image()
	img.convert(Image.FORMAT_RGBA8)
	return img


## The output with the video standing still: a moving clip can be a frame further
## on the deck than on the output.
func _still() -> Image:
	Engine.time_scale = 0.0
	await _draw(5)
	return await _shot(_main.output_world)


## The clip a deck shows; only after _still().
func _now(engine: Node) -> Image:
	var img: Image = engine.active_texture().get_image()
	img.convert(Image.FORMAT_RGBA8)
	return img


func _small(img: Image) -> Image:
	var s: Image = img.duplicate()
	s.resize(64, 36, Image.INTERPOLATE_TRILINEAR)
	return s


## Mean difference of two pictures, 0..255.
func _apart(a: Image, b: Image) -> float:
	return _small(a).compute_image_metrics(_small(b), false)["mean"]


func _is(c: Color, want: Color, slack: float = 0.12) -> bool:
	return absf(c.r - want.r) < slack and absf(c.g - want.g) < slack and absf(c.b - want.b) < slack


func _flat(c: Color) -> ImageTexture:
	var img := Image.create(64, 36, false, Image.FORMAT_RGBA8)
	img.fill(c)
	return ImageTexture.create_from_image(img)


## The output at u, v (0..1).
func _at(u: float, v: float) -> Color:
	var img := await _shot(_main.output_world)
	return img.get_pixel(int(u * (img.get_width() - 1)), int(v * (img.get_height() - 1)))


func _wait(cond: Callable, ms: int = 8000) -> bool:
	var t := Time.get_ticks_msec()
	while not cond.call():
		if Time.get_ticks_msec() - t > ms:
			return false
		await process_frame
		OS.delay_msec(4)
	return true


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		print("FAIL  this needs a real renderer: no --headless")
		quit(2)
		return
	_main = (load("res://scenes/Main.tscn") as PackedScene).instantiate()
	if not "_effects" in _main:
		print("FAIL  Main did not load (class cache? run --headless --editor --quit)")
		quit(2)
		return
	_main._tour_seen = true
	root.add_child(_main)
	await _wait(func() -> bool: return _main.clip_engine.clips.size() >= 4 and _main.clip_engine.current_index >= 0)
	await _wait(func() -> bool: return not is_instance_valid(_main._splash_layer), 6000)
	_main._set_effect(0)
	_main._set_lane_b_armed(false)   # whatever an earlier run saved
	_main._set_xfade_manual(0.0)
	await _decks()
	await _crossfade()
	await _warp()
	await _masks()
	await _image_mask()
	await _led()
	await _link()
	print("%d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


func _decks() -> void:
	var a: Node = _main.clip_engine
	var one := await _shot(_main.output_world)
	await _wait(func() -> bool: return false, 700)
	var two := await _shot(_main.output_world)
	_ok(_apart(one, Image.create(one.get_width(), one.get_height(), false, Image.FORMAT_RGBA8)) > 3.0, "lane A: a clip is on the output")
	_ok(_apart(one, two) > 0.3, "lane A: it moves", "%.1f" % _apart(one, two))
	for step: Array in [["NEXT", 1], ["NEXT", 1], ["PREV", -1]]:
		var want: int = posmod(a.current_index + step[1], a.clips.size())
		if step[1] > 0: a.next_clip()
		else: a.prev_clip()
		var came := await _wait(func() -> bool: return a.current_index == want)
		await _wait(func() -> bool: return false, 300)
		var out := await _still()
		var deck := _now(a)
		Engine.time_scale = 1.0
		_ok(came and _apart(out, deck) < 2.0, "%s: clip %d plays and is what the output shows" % [step[0], want + 1], "%.1f apart" % _apart(out, deck))
	var target: int = posmod(a.current_index + 2, a.clips.size())
	_main._on_grid_clip_activated(root.get_node("ClipLibrary").id_for_path(a.clips[target]))
	_ok(await _wait(func() -> bool: return a.current_index == target), "a tap in the clip grid plays that clip")


func _crossfade() -> void:
	_main._set_lane_b_armed(true)
	var b: Node = _main._clip_engine_b
	_ok(await _wait(func() -> bool: return b.current_index >= 0 and _main._lane_b_live()), "lane B: armed, a clip plays")
	await _wait(func() -> bool: return false, 700)
	_main._set_xfade_manual(1.0)
	var out := await _still()
	var deck := _now(b)
	Engine.time_scale = 1.0
	_ok(_apart(out, deck) < 2.0, "crossfade at B: the output is lane B's clip", "%.1f apart" % _apart(out, deck))
	# From here on two flat colours: what a pixel should be is then exact.
	_main._deck_a_rect.texture = _flat(Color.RED)
	_main._deck_b_rect.texture = _flat(Color.BLUE)
	for f: Array in [[0.0, Color.RED], [0.5, Color(0.5, 0, 0.5)], [1.0, Color.BLUE], [0.0, Color.RED]]:
		_main._set_xfade_manual(f[0])
		var c := await _at(0.5, 0.5)
		_ok(_is(c, f[1]), "crossfade %.1f" % f[0], str(c))
	for i in _main._effects.size():
		if _main._effects[i].name == "Solarize":
			_main._set_effect(i)
	_main._intensity_override = true
	_main._manual_intensity = 1.0
	var c := await _at(0.5, 0.5)
	_ok(_is(c, Color.CYAN), "INVERT works on the mixed picture", str(c))
	_main._set_effect(0)


func _warp() -> void:
	var size: Vector2 = _main._output_size()
	var was: Dictionary = _main.quad_warp.capture_state()
	_main.quad_warp.set_corner(0, size * 0.3)
	var corner := await _at(0.05, 0.05)
	var middle := await _at(0.6, 0.6)
	_ok(_is(corner, Color.BLACK) and _is(middle, Color.RED), "warp: the corner moves in, the rest stays", "%s %s" % [corner, middle])
	_main.quad_warp.restore_state(was)
	_ok(_is(await _at(0.05, 0.05), Color.RED), "warp: back where it was")


func _masks() -> void:
	var size: Vector2 = _main._output_size()
	var i: int = _main._region_comp.add_region(PackedVector2Array([Vector2(0, 0), Vector2(size.x * 0.5, 0), size * 0.5, Vector2(0, size.y * 0.5)]))
	_main._refresh_region_routing()
	var inside := await _at(0.25, 0.25)
	var outside := await _at(0.75, 0.75)
	_ok(_is(inside, Color.RED) and _is(outside, Color.BLACK), "mask: the picture inside it, black outside", "%s %s" % [inside, outside])
	for e in _main._effects.size():
		if _main._effects[e].name == "Solarize":
			_main._region_comp.set_effect(i, e)
	_main._last_region_intensity = -1.0
	inside = await _at(0.25, 0.25)
	_ok(_is(inside, Color.CYAN), "mask: its own effect", str(inside))
	_main._region_comp.remove_region(i)
	_main._refresh_region_routing()
	_ok(_is(await _at(0.75, 0.75), Color.RED), "mask removed: the whole picture is back")


func _image_mask() -> void:
	var img := Image.create(64, 36, false, Image.FORMAT_RGBA8)
	img.fill(Color.BLACK)
	img.fill_rect(Rect2i(32, 0, 32, 36), Color.WHITE)
	var path := OS.get_user_data_dir().path_join("_verify_mask.png")
	img.save_png(path)
	_ok(_main._mask_overlay.set_mask(path), "image mask: loads")
	var l := await _at(0.2, 0.5)
	var r := await _at(0.8, 0.5)
	_ok(_is(l, Color.BLACK) and _is(r, Color.RED), "image mask: black hides, white shows", "%s %s" % [l, r])
	_main._mask_overlay.set_invert(true)
	l = await _at(0.2, 0.5)
	r = await _at(0.8, 0.5)
	_ok(_is(l, Color.RED) and _is(r, Color.BLACK), "image mask: MASK INVERT swaps them", "%s %s" % [l, r])
	_main._mask_overlay.set_invert(false)
	_main._mask_overlay.clear_mask()
	DirAccess.remove_absolute(path)


func _led() -> void:
	if _main._ddp == null:
		print("--    LED panel: not in this build")
		return
	var udp := PacketPeerUDP.new()
	if udp.bind(LED_PORT, "127.0.0.1") != OK:
		_ok(false, "LED panel: port %d is free for the check" % LED_PORT)
		return
	_main._ddp.target_ip = "127.0.0.1"
	_main._set_ddp_enabled(true)
	var got := {"p": PackedByteArray()}
	await _wait(func() -> bool:
		while udp.get_available_packet_count() > 0:
			var p := udp.get_packet()
			if p.size() > 400 and p[10] > 100:
				got.p = p
		return not got.p.is_empty())
	var p: PackedByteArray = got.p
	_ok(p.size() > 400 and p[11] < 40 and p[12] < 40, "LED panel: the red picture arrives as DDP", "%d bytes" % p.size())
	_main._set_ddp_enabled(false)
	udp.close()


## The MJPEG body, sender and receiver of the app, on this machine. (H.264 and
## SRT are the Android plugin's: only a phone can show those.)
func _link() -> void:
	if not FeaturesS.is_pro():
		print("--    video link: not in this build")
		return
	var src: Node = load("res://scripts/net_source.gd").new()
	var snd: Node = load("res://scripts/net_sender.gd").new()
	root.add_child(src)
	root.add_child(snd)
	_ok(src.listen(LINK_PORT) == OK, "video link: the receiver listens")
	snd.set_source(_main.output_world.get_texture())
	snd.start("127.0.0.1", LINK_PORT)
	var c := {"c": Color.BLACK}
	await _wait(func() -> bool:
		var t: Texture2D = src.get_texture()
		var img: Image = t.get_image() if t != null and t.get_width() > 0 else null
		if img != null and not img.is_empty():
			c.c = img.get_pixel(img.get_width() / 2, img.get_height() / 2)
		return _is(c.c, Color.RED))
	_ok(_is(c.c, Color.RED), "video link: the output arrives at the other end", str(c.c))
	snd.stop()
	src.stop()
