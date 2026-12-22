extends SceneTree
## Headless check that the deck comes back as it was: change everything on a
## real Main, throw it away (a force-stop saves nothing), start a second one.
##
##   godot --headless --path <project> --script tools/verify_autosave.gd
##
##   1. Round trip of what used to be lost at every restart: lane B's clip and
##      slot, lane A's AUTO and slot, ASCII, the sliders that only write a
##      uniform, LFO sec/clip and Random rate. Sections of settings.cfg this
##      build doesn't know survive.
##   2. The autosave: on disk about 2 s after the last change, not before, in the
##      background; at most 5 s behind when the changes never stop; at once on
##      a pause.
##
## Uses the demo clips. Every config file is put back as it was afterwards.

const SafeFileS := preload("res://core/safe_file.gd")
const FILES := ["settings.cfg", "playlist.cfg", "sequence.tres", "sequence_b.tres", "regions.cfg",
	"warp.cfg", "calibration.cfg"]
## Effect → its _add_shader_slider rows: uniform → a value away from the default.
const FX := {
	"RGB Shift": {"amount": 0.031},
	"Kaleidoscope": {"segments": 11.0},
	"Feedback": {"zoom": 0.12, "rotation": 0.215, "decay": 0.67},
	"Pixelate": {"coarse_blocks": 41.0},
	"Chroma": {"amount": 0.052, "jitter": 0.013},
}

var _fails: int = 0
var _checks: int = 0
var _keep: Dictionary = {}   ## file name → its bytes before the test


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	if not cond:
		_fails += 1
	print("%s  %s%s" % ["ok  " if cond else "FAIL", what, ("  — " + detail) if detail != "" else ""])


func _frames(n: int) -> void:
	for i in n:
		await process_frame


## Starts from no saved setup at all; _restore_files puts the old one back.
func _set_files_aside() -> void:
	for f: String in FILES:
		var p := "user://" + f
		if FileAccess.file_exists(p):
			_keep[f] = FileAccess.get_file_as_bytes(p)
		SafeFileS.remove(p)


func _restore_files() -> void:
	for f: String in FILES:
		SafeFileS.remove("user://" + f)
		if _keep.has(f):
			var fa := FileAccess.open("user://" + f, FileAccess.WRITE)
			fa.store_buffer(_keep[f])
			fa.close()


## A Main, booted: the deck has its clips and the deferred restores have run.
func _boot() -> Node:
	var main: Node = (load("res://scenes/Main.tscn") as PackedScene).instantiate()
	main._tour_seen = true
	root.add_child(main)
	var t0 := Time.get_ticks_msec()
	while main.clip_engine.clips.size() < 4 and Time.get_ticks_msec() - t0 < 15000:
		await process_frame
	t0 = Time.get_ticks_msec()
	while main._lane_b_armed and main._clip_engine_b.clips.is_empty() and Time.get_ticks_msec() - t0 < 5000:
		await process_frame
	await _frames(6)
	return main


## Gone with nothing saved on the way out, like a force-stop.
func _kill(main: Node) -> void:
	root.remove_child(main)
	main.queue_free()
	await _frames(4)


## The uniform's slider in FX ▸ EFFECT SETTINGS (rows are built per effect).
func _fx_slider(main: Node, uniform: String) -> HSlider:
	for wrap: Node in main._fx_settings_box.get_children():
		if wrap.is_queued_for_deletion():
			continue
		var lbl := wrap.find_children("*", "Label", true, false)
		var sl := wrap.find_children("*", "HSlider", true, false)
		if not lbl.is_empty() and not sl.is_empty() and lbl[0].text == uniform.capitalize().to_upper():
			return sl[0]
	return null


func _effect_index(main: Node, fx: String) -> int:
	for i in main._effects.size():
		if str(main._effects[i].name) == fx:
			return i
	return -1


## The state this file is about, as plain data.
func _state(main: Node) -> Dictionary:
	var b: Node = main._clip_engine_b
	return {
		"lane A clip": main.clip_engine.clips[main.clip_engine.current_index].get_file(),
		"lane A sequence": main._lane_a.sequence.to_array(),
		"lane A auto": main._lane_a.auto, "lane A slot": main._lane_a.index,
		"lane B armed": main._lane_b_armed,
		"lane B clip": b.clips[b.current_index].get_file() if b != null and not b.clips.is_empty() else "",
		"lane B sequence": main._lane_b.sequence.to_array(),
		"lane B auto": main._lane_b.auto, "lane B slot": main._lane_b.index,
		"effect": str(main._effects[main._effect_index].name),
		"ASCII": [main._ascii_columns, main._ascii_spacing, main._ascii_mode, main._ascii_text],
		"effect sliders": main._fx_params,
		"LFO sec/clip": main._lfo_sec_per_clip, "Random rate": main._random_interval_sec,
	}


func _compare(was: Dictionary, now: Dictionary) -> void:
	for k: String in was:
		_ok(var_to_str(was[k]) == var_to_str(now.get(k)), "%s comes back" % k,
			"%s" % [now.get(k)] if var_to_str(was[k]) == var_to_str(now.get(k)) else "%s, was %s" % [now.get(k), was[k]])


func _run() -> void:
	_set_files_aside()
	var main: Node = await _boot()
	_ok(main.clip_engine.clips.size() >= 4, "(setup) the deck has clips", "%d" % main.clip_engine.clips.size())
	if _fails == 0:
		await _check_autosave(main)
		await _check_round_trip(main)
	_restore_files()
	print("verify_autosave: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


## A settings.cfg key as it is on the disk now (the .bak while there is no file).
func _on_disk(section: String, key: String) -> Variant:
	var cfg := ConfigFile.new()
	cfg.load("user://settings.cfg")
	return cfg.get_value(section, key, null)


# 2 ─────────────────────────────────────────────────────────────────────────
func _check_autosave(main: Node) -> void:
	main._save_all()
	var sl: HSlider = _mode_slider(main, "LFO SEC/CLIP")
	_ok(sl != null, "(setup) the LFO slider is there")
	var t0 := Time.get_ticks_msec()
	var moved := 0
	while Time.get_ticks_msec() - t0 < 1000:          # a drag: a change every frame for 1 s
		sl.value = 0.5 + 0.05 * (moved % 40)
		moved += 1
		await process_frame
	sl.value = 3.3
	var last := Time.get_ticks_msec()
	_ok(_on_disk("deck", "lfo_sec") != 3.3, "a drag does not save while it moves", "%d changes" % moved)
	while _on_disk("deck", "lfo_sec") != 3.3 and Time.get_ticks_msec() - last < 6000:
		await process_frame
	var took := Time.get_ticks_msec() - last
	_ok(took > 1900 and took < 2600, "it is on disk about 2 s after the last change", "%d ms" % took)

	# Changes that never stop: saved anyway, and not more often than every 5 s.
	var saves := 0
	var seen: Variant = _on_disk("deck", "random_sec")
	t0 = Time.get_ticks_msec()
	var n := 0
	while Time.get_ticks_msec() - t0 < 5600:
		n += 1
		main._random_interval_sec = 1.0 + 0.001 * n
		main._settings_dirty = true
		await process_frame
		if n % 10 == 0 and _on_disk("deck", "random_sec") != seen:
			seen = _on_disk("deck", "random_sec")
			saves += 1
	_ok(saves == 1, "with changes that never stop it saves after 5 s", "%d saves in 5.6 s" % saves)

	main._random_interval_sec = 0.75
	main._settings_dirty = true
	main.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	_ok(_on_disk("deck", "random_sec") == 0.75 and not main._settings_dirty, "a pause has it on disk before it returns")


func _mode_slider(main: Node, caption: String) -> HSlider:
	for lbl: Node in main._mode_panel.find_children("*", "Label", true, false):
		if lbl.text == caption:
			return lbl.get_parent().find_children("*", "HSlider", true, false)[0]
	return null


# 1 ─────────────────────────────────────────────────────────────────────────
func _check_round_trip(main: Node) -> void:
	var lib: Node = root.get_node("ClipLibrary")
	var clock: Node = root.get_node("BeatClock")
	clock.set_bpm(40.0)   # slow, so no slot steps while we look
	var clips: Array = main.clip_engine.clips
	var pat_a: Array[String] = []
	for i: int in [3, 1, 2, 0]:
		pat_a.append(lib.id_for_path(clips[i]))
	var pat_b: Array[String] = []
	for i: int in [0, 3, 1]:
		pat_b.append(lib.id_for_path(clips[i]))

	main._set_mode(main.SwitchMode.SEQUENTIAL)
	main._lane_a.beats_per_slot = 8
	main._lane_a.sequence.from_array(pat_a)
	main._set_lane_a_auto(true)
	main._advance_sequence_to(2)
	main.clip_engine.play_index(2)           # headless never cuts: put it there
	main._set_lane_b_armed(true)
	var t0 := Time.get_ticks_msec()
	while main._clip_engine_b.clips.size() < 4 and Time.get_ticks_msec() - t0 < 5000:
		await process_frame
	await _frames(4)
	main._lane_b.beats_per_slot = 8
	main._lane_b.sequence.from_array(pat_b)
	main._set_lane_b_auto(true)
	main._advance_lane_b_to(1)
	main._clip_engine_b.play_index(main._clip_engine_b.clips.find(clips[3]))

	for fx: String in FX:
		main._set_effect(_effect_index(main, fx))
		await _frames(1)
		for u: String in FX[fx]:
			var s := _fx_slider(main, u)
			_ok(s != null, "(setup) %s has a slider for %s" % [fx, u])
			if s != null:
				s.value = FX[fx][u]
	main._set_effect(_effect_index(main, "ASCII"))
	await _frames(1)
	_fx_slider(main, "density").value = 160.0
	_fx_slider(main, "spacing").value = 1.35
	main._set_ascii_mode(3)
	main._set_ascii_text("ÑAM 42")
	main._lfo_sec_per_clip = 1.25
	main._random_interval_sec = 2.4
	main._set_effect(_effect_index(main, "Feedback"))

	main._save_settings()
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	cfg.set_value("receivers", "delay_ms", 120)       # another edition's section
	var fx_all: Dictionary = cfg.get_value("fx", "params")
	fx_all["HUD Rings"] = {"thickness": 0.03}         # an effect this build may not have
	cfg.set_value("fx", "params", fx_all)
	SafeFileS.save_cfg(cfg, "user://settings.cfg", true)
	main._fx_params["HUD Rings"] = {"thickness": 0.03}

	var was := _state(main)
	await _kill(main)
	main = await _boot()
	_compare(was, _state(main))
	_ok(main._seq_drives(), "lane A's sequence is what drives the deck again")
	_ok(main._lane_b_drives(), "lane B's too")
	for fx: String in FX:
		main._set_effect(_effect_index(main, fx))
		await _frames(1)
		var mat: ShaderMaterial = main.shader_slot.get_shader_material()
		for u: String in FX[fx]:
			var s := _fx_slider(main, u)
			_ok(is_equal_approx(float(mat.get_shader_parameter(u)), FX[fx][u]) and s != null
				and is_equal_approx(s.value, FX[fx][u]), "%s %s is in the shader and on its slider" % [fx, u],
				"%s / %s" % [mat.get_shader_parameter(u), s.value if s != null else -1.0])
	main._save_settings()
	cfg = ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	_ok(int(cfg.get_value("receivers", "delay_ms", 0)) == 120, "a section this build doesn't know survives a save")
	await _kill(main)
