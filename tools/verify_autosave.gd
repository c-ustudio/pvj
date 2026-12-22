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
##   3. The global warp and the masks: saved as they change, without SAVE or
##      DONE; ESC still goes back; a start alone, or the deck cutting, saves
##      nothing; a file from before the live warp opens with slot 1.
##   4. A display with another shape: warp and masks keep their place in the
##      picture, there and back.
##   5. Every file damaged at the next start: the .bak copies bring it all back;
##      with those damaged too, the app starts fresh and keeps the files.
##   6. Projects: SAVE AS, everything changed in the copy, then each one opened
##      again: both come back whole, nothing of one in the other.
##
## Uses the demo clips. Every config file is put back as it was afterwards.

const SafeFileS := preload("res://core/safe_file.gd")
const ProjectsS := preload("res://core/projects.gd")
const HOME := "user://_verify_autosave"   ## the projects of step 6
const FILES := ["settings.cfg", "playlist.cfg", "sequence.tres", "sequence_b.tres", "regions.cfg",
	"warp.cfg", "calibration.cfg", "phone.cfg"]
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
		"warp": _warp_of(main), "warp slot": main._warp.current_slot(),
		"masks": _masks_of(main),
	}


## Both as fractions of the output, rounded: px at 32 bits, there and back.
func _warp_of(main: Node) -> String:
	var cfg := ConfigFile.new()
	main.quad_warp.save_to(cfg, "w", main._output_size())
	return _rounded(cfg)


func _masks_of(main: Node) -> String:
	var all: ConfigFile = main._region_editor._fill()
	var cfg := ConfigFile.new()
	RegionEditor._copy_regions(all, cfg)
	return _rounded(cfg)


func _rounded(cfg: ConfigFile) -> String:
	var out: PackedStringArray = []
	for sec in cfg.get_sections():
		for k in cfg.get_section_keys(sec):
			var v: Variant = cfg.get_value(sec, k)
			if v is PackedVector2Array:
				var pts: Array = []
				for p: Vector2 in v:
					pts.append(p.snapped(Vector2(0.0001, 0.0001)))
				# A mesh nobody touched is [] until it is loaded, then zeros.
				v = [] if pts.all(func(p: Vector2) -> bool: return p == Vector2.ZERO) else pts
			elif v is Rect2:
				v = [v.position.snapped(Vector2(0.0001, 0.0001)), v.size.snapped(Vector2(0.0001, 0.0001))]
			out.append("%s/%s=%s" % [sec, k, v])
	return " ".join(out)


func _compare(was: Dictionary, now: Dictionary) -> void:
	for k: String in was:
		var same := var_to_str(was[k]) == var_to_str(now.get(k))
		_ok(same, "%s comes back" % k, str(now.get(k)).left(160) if same else "%s, was %s" % [now.get(k), was[k]])


func _run() -> void:
	SafeFileS.project_dir = ""   # the setup files in user:// itself: no project open
	_set_files_aside()
	# A warp slot from a version without the live warp.
	var old := ConfigFile.new()
	old.set_value("slot_1", "corners", PackedVector2Array([Vector2(0.1, 0.1), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]))
	old.save("user://warp.cfg")
	var main: Node = await _boot()
	_ok(main.clip_engine.clips.size() >= 4, "(setup) the deck has clips", "%d" % main.clip_engine.clips.size())
	if _fails == 0:
		await _check_mapping_clocks(main)
		await _check_autosave(main)
		await _check_round_trip(main)
		await _check_projects()
	_restore_files()
	print("verify_autosave: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


## A settings.cfg key as it is on the disk now; null while a write is running
## (Windows can't rename over a file this test has open).
func _on_disk(section: String, key: String) -> Variant:
	if SafeFileS._task != -1:
		return null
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
		var now: Variant = _on_disk("deck", "random_sec") if n % 10 == 0 else null
		if now != null and now != seen:
			seen = now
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
## Everything the autosave covers, away from its default.
func _change_everything(main: Node) -> void:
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
	_change_mapping(main)
	main._set_effect(_effect_index(main, "Feedback"))


func _check_round_trip(main: Node) -> void:
	await _change_everything(main)
	main._save_settings()
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	cfg.set_value("other_edition", "delay_ms", 120)   # another edition's section
	var fx_all: Dictionary = cfg.get_value("fx", "params")
	fx_all["HUD Rings"] = {"thickness": 0.03}         # an effect this build may not have
	cfg.set_value("fx", "params", fx_all)
	SafeFileS.save_cfg(cfg, "user://settings.cfg", true)
	main._fx_params["HUD Rings"] = {"thickness": 0.03}

	# The mapping has had no SAVE and no DONE: only the autosave writes it.
	var t1 := Time.get_ticks_msec()
	while (main._warp_clock.waiting or main._masks_clock.waiting) and Time.get_ticks_msec() - t1 < 5000:
		await process_frame
	_ok(not main._warp_clock.waiting and not main._masks_clock.waiting, "warp and masks were autosaved",
		"%d ms" % (Time.get_ticks_msec() - t1))
	SafeFileS.flush()
	var was := _state(main)
	await _kill(main)
	main = await _boot()
	_compare(was, _state(main))
	var slots := ConfigFile.new()
	slots.load("user://warp.cfg")
	_ok(slots.get_value("slot_1", "corners")[0].is_equal_approx(Vector2(0.1, 0.1)), "the warp slots are left alone")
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
	_ok(int(cfg.get_value("other_edition", "delay_ms", 0)) == 120, "a section this build doesn't know survives a save")
	main._set_effect(_effect_index(main, "Feedback"))
	main._save_all()
	await _check_other_display(main)
	await _kill(main)
	await _check_damaged(was)


## A keystone with a mesh, slot 4 armed; three masks with the editor open.
func _change_mapping(main: Node) -> void:
	main._enter_warp()
	main.quad_warp.set_corner(0, Vector2(150, 90))
	main.quad_warp.set_corner(2, Vector2(1800, 1010))
	main.quad_warp.set_mesh_mode(true)
	main.quad_warp.set_grid_size(4, 3)
	main.quad_warp.set_control_point(5, main.quad_warp.control_point(5) + Vector2(31, -17))
	for i in 3:
		main._warp._cycle_slot()
	main._warp._done_pressed()
	var comp: RegionCompositor = main._region_comp
	main._region_editor.set_active(true)
	comp.add_region(PackedVector2Array([Vector2(200, 200), Vector2(900, 240), Vector2(860, 800), Vector2(180, 700)]))
	comp.add_region(PackedVector2Array([Vector2(1100, 300), Vector2(1700, 300), Vector2(1400, 900)]))
	comp.set_effect(0, 3)
	comp.fit_warp_to_mask(0)
	comp.rotate_region(1, 0.4, comp.region_centroid(1))
	comp.set_content_scale(1, Vector2(1.5, 0.8))
	comp.set_content_offset(1, Vector2(0.1, -0.05))
	var clips: Array = main.clip_engine.clips
	comp.add_to_list(1, clips[4])
	comp.add_to_list(1, clips[5])
	comp.step_clip(1, 1)


# 3 ─────────────────────────────────────────────────────────────────────────
func _check_mapping_clocks(main: Node) -> void:
	_ok(main.quad_warp.corners[0].is_equal_approx(Vector2(192, 108)), "no live warp in the file: slot 1 is opened",
		str(main.quad_warp.corners[0]))
	var comp: RegionCompositor = main._region_comp
	comp.set_source(main._source_texture())   # what every cut of the deck does
	comp.set_checker(true)
	comp.set_checker(false)
	_ok(not main._warp_clock.waiting and not main._masks_clock.waiting, "a start, a cut and the CHECKER save nothing")

	# ESC. The autosave has already written the edits it throws away.
	var ed: RegionEditor = main._region_editor
	comp.add_region(PackedVector2Array([Vector2(10, 10), Vector2(300, 10), Vector2(150, 200)]))   # before the editor opens
	ed.set_active(true)
	var before := _masks_of(main)
	comp.set_points(0, PackedVector2Array([Vector2(500, 500), Vector2(900, 500), Vector2(700, 900)]))
	comp.add_region(PackedVector2Array([Vector2(1000, 10), Vector2(1300, 10), Vector2(1150, 200)]))
	ed.autosave()
	SafeFileS.flush()
	var disk := ConfigFile.new()
	disk.load("user://regions.cfg")
	_ok(int(disk.get_value("regions", "count")) == 2, "an edit is on disk with the mask editor still open")
	ed._esc()
	_ok(_masks_of(main) == before and comp.region_count() == 1, "ESC brings back the masks as they were when it opened")
	SafeFileS.flush()
	disk.load("user://regions.cfg")
	_ok(int(disk.get_value("regions", "count")) == 1, "… on disk too")
	ed.set_active(true)
	comp.clear()
	ed._done()
	_ok(comp.region_count() == 0, "(setup) no masks")


# 4 ─────────────────────────────────────────────────────────────────────────
func _check_other_display(main: Node) -> void:
	var warp := _warp_of(main)
	var masks := _masks_of(main)
	main._tex_output_active = true
	main._hdmi = FakeHdmi.new()
	main._on_texture_output_ready(1280, 800)
	_ok(main._output_size() == Vector2(1280, 800), "(setup) the output follows a 1280x800 projector", str(main._output_size()))
	_ok(_warp_of(main) == warp, "the warp keeps its place in the picture")
	_ok(_masks_of(main) == masks, "the masks keep theirs")
	main._save_all()
	main._on_texture_output_ready(1920, 1080)
	_ok(_warp_of(main) == warp and _masks_of(main) == masks, "and back on a 16:9 one")
	main._save_all()
	main._tex_output_active = false
	main._hdmi = null
	await _frames(2)


## Stands in for the PocketVJPresentation plugin: takes every call.
class FakeHdmi:
	func setSourceTexture(_id: int, _w: int, _h: int) -> void:
		pass


# 5 ─────────────────────────────────────────────────────────────────────────
func _check_damaged(was: Dictionary) -> void:
	var files := ["settings.cfg", "sequence.tres", "sequence_b.tres", "regions.cfg", "warp.cfg"]
	# One more save of the same state, so the .bak copies hold it too.
	for f: String in files:
		SafeFileS.save_text(FileAccess.get_file_as_string("user://" + f), "user://" + f, true)
	for f: String in files:
		var torn := FileAccess.get_file_as_bytes("user://" + f)
		_put("user://" + f, torn.slice(0, torn.size() / 2))
	var main: Node = await _boot()
	_compare(was, _state(main))
	var notices := _notices()
	_ok(notices.size() == files.size() and notices[0].ends_with("GOOD COPY RESTORED"), "one notice per file", str(notices))
	await _kill(main)

	for f: String in files:
		_put("user://" + f, PackedByteArray())
		_put("user://" + f + ".bak", "[half".to_utf8_buffer())
	main = await _boot()
	main._ensure_lane_b_model()   # read when lane B is first used, not at a start without it
	notices = _notices()
	_ok(notices.size() == files.size() and notices[0].ends_with("STARTED FRESH, FILE KEPT"),
		"with the .bak copies damaged too it starts, fresh, and says so", str(notices))
	_ok(main._region_comp.region_count() == 0 and not main._lane_a.auto and main._fx_params.is_empty(), "… with the defaults")
	main._save_all()
	var kept := 0
	for f in DirAccess.get_files_at("user://"):
		if f.contains(".damaged-"):
			kept += 1
			DirAccess.remove_absolute("user://" + f)
	_ok(kept == files.size() * 3, "… and every damaged file is still there", "%d" % kept)
	await _kill(main)


# 6 ─────────────────────────────────────────────────────────────────────────
func _dialog(main: Node) -> M8Dialog:
	for d: Node in main._chrome_layer.get_children():
		if d is M8Dialog and not d.is_queued_for_deletion():
			return d
	return null


func _check_projects() -> void:
	ProjectsS._rmtree(HOME)
	ProjectsS.home = HOME
	ProjectsS.start()
	var first := ProjectsS.open_id
	var main: Node = await _boot()
	await _change_everything(main)
	var was := _state(main)

	main._ask_save_as()
	_dialog(main)._field.text = "Venue B"
	_dialog(main)._accept()
	_ok(ProjectsS.open_name == "Venue B" and main._cell_project[1].text == "VENUE B", "SAVE AS: the bar shows the copy",
		main._cell_project[1].text)
	_compare(was, _state(main))
	main._enter_warp()
	main.quad_warp.set_mesh_mode(false)
	main.quad_warp.set_corner(0, Vector2(300, 200))
	main._warp._done_pressed()
	main._region_editor.set_active(true)
	main._region_comp.remove_region(0)
	main._region_editor._done()
	main._set_effect(_effect_index(main, "Pixelate"))
	main._set_ascii_text("B")
	main._lfo_sec_per_clip = 0.5
	for lane in [main._lane_a, main._lane_b]:
		var turned: Array[String] = lane.sequence.to_array()
		turned.reverse()
		lane.sequence.from_array(turned)
	main._set_lane_a_auto(false)
	main.clip_engine.play_index(5)
	main._clip_engine_b.play_index(6)
	var copy := _state(main)
	var same: PackedStringArray = []
	for k in ["lane A clip", "lane B clip", "lane A sequence", "lane B sequence", "lane A auto", "effect", "ASCII", "LFO sec/clip",
			"warp", "masks"]:
		if var_to_str(copy[k]) == var_to_str(was[k]):
			same.append(k)
	_ok(same.is_empty(), "(setup) the copy is different now", str(same))

	# What OPEN does, up to the restart itself.
	main._settings_dirty = true
	main._save_all()
	var second := ProjectsS.open_id
	_ok(ProjectsS.open_at_next_start(first), "OPEN My project")
	await _kill(main)
	ProjectsS.start()
	main = await _boot()
	_ok(main._cell_project[1].text == "MY PROJECT", "the bar shows it", main._cell_project[1].text)
	_compare(was, _state(main))
	ProjectsS.open_at_next_start(second)
	await _kill(main)
	ProjectsS.start()
	main = await _boot()
	_compare(copy, _state(main))
	await _kill(main)
	SafeFileS.flush()
	SafeFileS.project_dir = ""
	ProjectsS.home = "user://"
	ProjectsS._rmtree(HOME)


func _put(path: String, bytes: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()


func _notices() -> PackedStringArray:
	var out: PackedStringArray = []
	while true:
		var n: String = SafeFileS.take_notice()
		if n == "":
			return out
		out.append(n)
	return out
