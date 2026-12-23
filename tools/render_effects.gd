extends SceneTree
## Every effect really changes the picture, and so does every one of its controls.
##
##   godot --path <project> --rendering-driver opengl3 --audio-driver Dummy --fixed-fps 60 \
##         --disable-vsync --resolution 320x180 --script tools/render_effects.gd
##
## ⚠️ NOT --headless: the headless renderer draws nothing. This needs a real GL
## driver and opens a small window. Run it with its own user:// (APPDATA).
## Read the last line, not the exit code: on Windows the window can crash closing.
##
## It boots the real Main and picks effects through _set_effect, as the FX panel
## does. The effect stage gets a known moving picture; what comes out is
## compared with what went in, so "Off" must be exactly 0.
##   1. Each effect with its default settings, as a share of its full look
##      (intensity 1): without a mic (never allowed, refused), with a mic in a
##      quiet room, and with music (level 0.65, the median of Session 23).
##      Without a mic nothing can drive the effect, so it has to show by itself.
##   2. Each slider at its two ends, each choice against the first one.
## `-- --clip` uses frames of a real clip instead of the test card.

const LEVELS := {"no mic": 0.0, "quiet": 0.0, "music": 0.65}
const STRONG := 0.5          ## without a mic: at least this share of the full look
const STEP := 10             ## of 255: a pixel counts as changed from here on
const VISIBLE := 5.0         ## % of the pixels that must have changed
const CONTROL := 0.5         ## % for a slider's two ends
const CARDS := 12

var _fails := 0
var _checks := 0
var _cards: Array[Image] = []
var _tex: ImageTexture       ## what the effect stage gets; its picture changes every frame
var _n := 0                  ## frames since the last _start()
var _main: Node


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String) -> void:
	_checks += 1
	_fails += 0 if cond else 1
	print("%s  %s" % ["ok  " if cond else "FAIL", what])


## A picture with what clips have: soft tones, hard edges, colour, black.
func _card(i: int) -> Image:
	var small := Image.create(480, 270, false, Image.FORMAT_RGBA8)
	for y in 270:
		for x in 480:
			var u := x / 480.0
			var v := y / 270.0
			var c := Color(0.5 + 0.5 * sin(u * 9.0 + v * 4.0), 0.5 + 0.5 * sin(v * 8.0 - u * 3.0 + 2.0), 0.5 + 0.5 * cos(u * 6.0 + 1.0))
			if (int(x / 24) + int(y / 24)) % 5 == 0:
				c = Color.BLACK
			elif (int(x / 16) * 7 + int(y / 16) * 3) % 11 == 0:
				c = Color.WHITE
			if absi(x - (60 + i * 30)) < 14:      # the moving part
				c = Color(1.0, 0.85, 0.1)
			small.set_pixel(x, y, c)
	small.resize(_main.shader_slot.size.x, _main.shader_slot.size.y, Image.INTERPOLATE_BILINEAR)
	return small


func _feed() -> void:
	# update(), not another texture: a TextureRect only shows a new one a frame later.
	_tex.update(_cards[_n % CARDS])
	if _main.shader_slot.display.texture != _tex:
		_main.shader_slot.set_input(_tex)


func _draw(frames: int) -> void:
	for i in frames:
		await RenderingServer.frame_post_draw
		_n += 1


func _grab() -> Image:
	await RenderingServer.frame_post_draw      # shows card _n
	var img: Image = _main.shader_slot.get_texture().get_image()
	img.convert(Image.FORMAT_RGBA8)
	return img


## [% of pixels changed by STEP or more, mean change of 255]
func _diff(a: Image, b: Image) -> Array:
	var da := a.get_data()
	var db := b.get_data()
	var hit := 0
	var sum := 0
	var n := 0
	for o in range(0, da.size() - 4, 4 * 41):
		var r := absi(da[o] - db[o])
		var g := absi(da[o + 1] - db[o + 1])
		var bl := absi(da[o + 2] - db[o + 2])
		sum += r + g + bl
		if r >= STEP or g >= STEP or bl >= STEP:
			hit += 1
		n += 1
	return [100.0 * hit / n, sum / (3.0 * n)]


func _level(v: float) -> void:
	var bus: Node = root.get_node("GlobalBus")
	bus.level = v
	bus.hit = v
	bus.low = v


## Four moments, the strongest counts: some effects pulse.
func _best(history: bool) -> Array:
	await _draw(40 if history else 3)
	var best := [0.0, 0.0]
	for k in 4:
		await _draw(23)
		var card := _cards[_n % CARDS]
		var d := _diff(await _grab(), card)
		if d[1] > best[1]:
			best = d
	return best


## The output for the current settings, always reached the same way.
func _look(history: bool) -> Image:
	_n = 0
	_main.shader_slot._slice_index = 0
	await _draw(CARDS * 6 if history else 2)
	return await _grab()


func _sliders() -> Array:
	var out: Array = []
	for wrap: Node in _main._fx_settings_box.get_children():
		if wrap.is_queued_for_deletion():
			continue
		var sl := wrap.find_children("*", "HSlider", true, false)
		if not sl.is_empty():
			out.append([(wrap.find_children("*", "Label", true, false)[0] as Label).text, sl[0]])
	return out


func _run() -> void:
	var t0 := Time.get_ticks_msec()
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
	await _draw(30)
	root.get_node("GlobalBus").set_process(false)
	if "--clip" in OS.get_cmdline_user_args():
		_main._set_effect(0)
		await _draw(90)
		for i in CARDS:
			await _draw(3)
			var img: Image = _main.clip_engine.active_texture().get_image()
			img.convert(Image.FORMAT_RGBA8)
			img.resize(_main.shader_slot.size.x, _main.shader_slot.size.y)
			_cards.append(img)
	else:
		for i in CARDS:
			_cards.append(_card(i))
	_tex = ImageTexture.create_from_image(_cards[0])
	RenderingServer.frame_pre_draw.connect(_feed)

	print("effect          share of the full look:  no mic   quiet   music   (pixels changed, no mic / music)")
	for i in _main._effects.size():
		var fx: Dictionary = _main._effects[i]
		if fx.get("hidden", false):
			print("%s: hidden, not checked" % fx.name)
			continue
		var history: bool = fx.get("history", false) or fx.get("slices", false)
		_main._set_effect(i)
		_main._manual_intensity = 1.0
		_main._intensity_override = true
		var full := await _best(history)
		_main._intensity_override = false
		var got := {}
		var share := {}
		for l: String in LEVELS:
			root.get_node("GlobalBus").mic_active = l != "no mic"
			_level(LEVELS[l])
			got[l] = await _best(history)
			share[l] = got[l][1] / full[1] if full[1] > 0.0 else 0.0
		print("%-14s %34.0f %% %5.0f %% %5.0f %%   (%.0f %% / %.0f %%)" % [fx.name, share["no mic"] * 100,
			share.quiet * 100, share.music * 100, got["no mic"][0], got.music[0]])
		if fx.shader == null:
			_ok(got.music[0] == 0.0 and got["no mic"][0] == 0.0, "Off is the picture as it came in")
			continue
		if str(fx.name) in ["Crowd", "HUD", "HUD Rings"]:
			continue                        # drawn on tracked people: nobody here
		_ok(got["no mic"][0] >= VISIBLE and share["no mic"] >= STRONG,
			"%s, defaults, no mic: %.0f %% of its full look" % [fx.name, share["no mic"] * 100])
		_ok(got.music[0] >= VISIBLE, "%s, defaults, with music: %.0f %% of the pixels change" % [fx.name, got.music[0]])
		await _controls(str(fx.name), history)
	print("%d checks, %d failed, %.0f s" % [_checks, _fails, (Time.get_ticks_msec() - t0) / 1000.0])
	quit(1 if _fails > 0 else 0)


## With music, and TIME standing still, so only the control can change anything.
func _controls(fx: String, history: bool) -> void:
	for c: Array in [["mode", "_ascii_mode_buttons", "ASCII"], ["pattern", "_displace_pattern_buttons", "Displace"],
			["blend", "_trails_blend_buttons", "Trails"], ["direction", "_slitscan_dir_buttons", "Slit-Scan"],
			["mode", "_solarize_mode_buttons", "Solarize"]]:
		if c[2] != fx:
			continue
		var count: int = _main.get(c[1]).size()
		_main.get(c[1])[0].pressed.emit()
		Engine.time_scale = 0.0
		var first := await _look(history)
		for b in range(1, count):
			var name: String = _main.get(c[1])[b].text
			_main.get(c[1])[b].pressed.emit()
			await _draw(3)                  # some choices rebuild the rows
			var d := _diff(first, await _look(history))
			_ok(d[0] >= CONTROL, "%s ▸ %s %s: %.1f %% differs from the first" % [fx, c[0], name, d[0]])
			await _slider_ends("%s %s" % [fx, name], history)
		_main.get(c[1])[0].pressed.emit()
		await _draw(3)
		Engine.time_scale = 1.0
	Engine.time_scale = 0.0
	await _slider_ends(fx, history)
	Engine.time_scale = 1.0


func _slider_ends(what: String, history: bool) -> void:
	for k in _sliders().size():
		var row: Array = _sliders()[k]
		var sl: HSlider = row[1]
		var was := sl.value
		sl.value = sl.min_value
		var lo := await _look(history)
		var again := await _look(history)
		sl.value = sl.max_value
		var hi := await _look(history)
		sl.value = was
		var noise: float = _diff(lo, again)[0]
		var d: float = _diff(lo, hi)[0]
		_ok(d >= CONTROL and d > noise * 2.0, "%s ▸ %s, lowest against highest: %.1f %% (same twice: %.1f %%)" % [what, row[0], d, noise])
