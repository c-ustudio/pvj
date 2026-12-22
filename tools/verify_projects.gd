extends SceneTree
## Headless check of projects (core/projects.gd): several setups side by side,
## each in its own folder, one of them open.
##
##   godot --headless --path <project> --script tools/verify_projects.gd
##
##   1. The first launch after the update: the setup in user:// becomes "My
##      project", byte for byte, .bak copies and slots included; the old files
##      stay; a second start does not do it again. A launch killed half-way
##      starts over. A fresh install gets an empty "My project".
##   2. Save As: a copy under a new name, open at once; the original no longer
##      changes. Killed half-way, there is no half project.
##   3. Open is for the next start; until then saves go to the project that is
##      still running.
##   4. Names: one project per name, whatever the case; Rename.
##   5. Delete: the project's folder and nothing else; never the open one. A
##      mask image another project uses survives the self-clean.
##   6. A phone that can't write: Save says so, Save As and Open change nothing.
##   7. SAVE SETUP reads, and RESTORE SETUP replaces, the open project.
##   8. A project whose clips are gone: it starts, the lanes stay empty, one
##      line says so, the rest works, and saving forgets none of the clips.
##   9. The PROJECT cell: its name, the menu, a name asked again when it is
##      taken, the OPEN list with dates, and a question first when HDMI, the
##      video link or the LED panel is running, or a recording.
##  10. What belongs to the phone (user://phone.cfg): OSC in, the device name and
##      TV OUT's receivers never come from a project or go into one, and OSC in
##      is off after every OPEN. Venue settings (display mode, screen flip, OSC
##      out, link and LED targets) do travel. With --pro the listener is
##      looked at too.
##
## Works in a scratch folder (Projects.home), never on the projects of this PC.

const SafeFileS := preload("res://core/safe_file.gd")
const ProjectsS := preload("res://core/projects.gd")
const HOME := "user://_verify_projects"

var _fails: int = 0
var _checks: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	if not cond:
		_fails += 1
	print("%s  %s%s" % ["ok  " if cond else "FAIL", what, ("  — " + detail) if detail != "" else ""])


func _put(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _text(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else "(none)"


## Saves `v` in setup file `file` the way the app does, and on to the disk.
func _save(file: String, v: String) -> void:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://" + file)
	cfg.set_value("t", "v", v)
	SafeFileS.save_cfg(cfg, "user://" + file, true)


func _load(file: String) -> String:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://" + file)
	return str(cfg.get_value("t", "v", "(none)"))


func _names() -> Array:
	return ProjectsS.list().map(func(p: Dictionary) -> String: return p.name)


func _id_of(name: String) -> String:
	for p: Dictionary in ProjectsS.list():
		if p.name == name:
			return p.id
	return ""


func _fresh() -> void:
	SafeFileS.flush()
	SafeFileS.project_dir = ""
	ProjectsS._rmtree(HOME)
	DirAccess.make_dir_recursive_absolute(HOME)


func _run() -> void:
	var was := [ProjectsS.home, ProjectsS.open_id, ProjectsS.open_name, SafeFileS.project_dir]
	ProjectsS.home = HOME
	_check_first_launch()
	_check_save_as_and_open()
	_check_names()
	_check_delete()
	_check_no_room()
	_check_setup_zip()
	await _check_missing_clips()
	await _check_menu()
	await _check_phone_settings()
	_fresh()
	DirAccess.remove_absolute(HOME)
	ProjectsS.home = was[0]
	ProjectsS.open_id = was[1]
	ProjectsS.open_name = was[2]
	SafeFileS.project_dir = was[3]
	print("verify_projects: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


# 1 ─────────────────────────────────────────────────────────────────────────
func _check_first_launch() -> void:
	_fresh()
	var old := {
		"settings.cfg": "[deck]\nbpm=97.0\n[other_edition]\nx=1\n", "settings.cfg.bak": "[deck]\nbpm=96.0\n",
		"playlist.cfg": "[playlist]\norder=PackedStringArray(\"b.mp4\", \"a.mp4\")\n",
		"sequence.tres": "[resource]\nentries = Array[String]([\"0a\"])\n", "sequence_b.tres": "[resource]\nentries = []\n",
		"regions.cfg": "[regions]\ncount=0\n", "warp.cfg": "[slot_1]\nx=1\n", "calibration.cfg": "[c]\nx=1\n",
		"sequences/slot_3.tres": "[resource]\nlabel = \"warmup\"\n", "mask_sets/set_2.cfg": "[regions]\ncount=1\n",
	}
	for f: String in old:
		_put(HOME.path_join(f), old[f])
	_put(HOME.path_join("warp.cfg.damaged-1"), "torn")
	_put(HOME.path_join("clips/a.mp4"), "clip")
	# The launch before this one died while copying.
	_put(HOME.path_join("projects/.new-p1/settings.cfg"), "[deck]\nbp")
	ProjectsS.start()
	var all := ProjectsS.list()
	_ok(all.size() == 1 and all[0].name == "My project" and ProjectsS.open_name == "My project",
		"the first launch makes one project, My project", str(_names()))
	var dir := SafeFileS.project_dir
	_ok(dir == ProjectsS.folder(all[0].id), "… and it is the open one", dir)
	var differ: PackedStringArray = []
	for f: String in old:
		if _text(dir.path_join(f)) != old[f] or _text(HOME.path_join(f)) != old[f]:
			differ.append(f)
	_ok(differ.is_empty(), "every setup file is in it, byte for byte, and the old ones are still there", str(differ))
	_ok(not DirAccess.dir_exists_absolute(HOME.path_join("projects/.new-p1")), "a copy a kill cut short is gone")
	var cfg := ConfigFile.new()
	_ok(SafeFileS.load_cfg(cfg, "user://settings.cfg") == OK and cfg.get_value("deck", "bpm") == 97.0
		and cfg.has_section("other_edition"), "the app reads its settings from it, unknown sections too")
	_save("warp.cfg", "new")
	ProjectsS.start()
	_ok(ProjectsS.list().size() == 1 and _load("warp.cfg") == "new", "the next start opens it again and copies nothing over it")
	_ok(SafeFileS.at("user://storage.cfg") == "user://storage.cfg" and SafeFileS.at("user://masks/m.png") == "user://masks/m.png"
		and SafeFileS.at("user://sequences/slot_1.tres") == dir.path_join("sequences/slot_1.tres"),
		"the library's own files stay outside projects")

	_fresh()
	ProjectsS.start()
	_ok(_names() == ["My project"] and _load("settings.cfg") == "(none)", "a fresh install starts with an empty My project")


# 2, 3 ──────────────────────────────────────────────────────────────────────
func _check_save_as_and_open() -> void:
	_fresh()
	ProjectsS.start()
	var a := ProjectsS.open_id
	_save("warp.cfg", "A")
	_ok(ProjectsS.save_as("Venue B"), "Save As")
	var b := ProjectsS.open_id
	_ok(b != a and ProjectsS.open_name == "Venue B" and _load("warp.cfg") == "A" and _names() == ["Venue B", "My project"],
		"the copy has everything and is the open one", str(_names()))
	_save("warp.cfg", "B")
	_save("mask_sets/set_1.cfg", "B")
	_ok(_text(ProjectsS.folder(a).path_join("warp.cfg")).contains("\"A\"")
		and not FileAccess.file_exists(ProjectsS.folder(a).path_join("mask_sets/set_1.cfg")), "changes no longer reach the original")
	ProjectsS.start()
	_ok(ProjectsS.open_id == b and _load("warp.cfg") == "B", "after a kill the copy is still the open one")

	_ok(ProjectsS.open_at_next_start(a) and ProjectsS.open_id == b, "Open is for the next start")
	_save("warp.cfg", "B2")
	_ok(_text(ProjectsS.folder(b).path_join("warp.cfg")).contains("\"B2\"")
		and _text(ProjectsS.folder(a).path_join("warp.cfg")).contains("\"A\""), "a save before the restart stays in the running project")
	ProjectsS.start()
	_ok(ProjectsS.open_name == "My project" and _load("warp.cfg") == "A" and _load("mask_sets/set_1.cfg") == "(none)",
		"the next start has the other project, and nothing of this one")
	ProjectsS.open_at_next_start(b)
	ProjectsS.start()
	_ok(_load("warp.cfg") == "B2" and _load("mask_sets/set_1.cfg") == "B", "and back")
	_ok(not ProjectsS.open_at_next_start("nope"), "a project that is not there can't be opened")

	# A Save As killed before its last step: no half project, the old one open.
	_put(ProjectsS.folder(".new-p9").path_join("settings.cfg"), "[t]")
	ProjectsS.start()
	_ok(ProjectsS.open_id == b and ProjectsS.list().size() == 2
		and not DirAccess.dir_exists_absolute(ProjectsS.folder(".new-p9")), "a Save As cut short leaves nothing behind")


# 4 ─────────────────────────────────────────────────────────────────────────
func _check_names() -> void:
	_ok(ProjectsS.name_problem("venue b") != "" and ProjectsS.name_problem("") != "" and ProjectsS.name_problem("Venue C") == "",
		"one project per name, whatever the case")
	_ok(ProjectsS.name_problem("VENUE B", ProjectsS.open_id) == "", "a project can keep its own name in capitals")
	_ok(ProjectsS.free_name("Venue B") == "Venue B 2" and ProjectsS.free_name("Hall 9") == "Hall 9", "Save As proposes a free name")
	_ok(ProjectsS.clean_name("  Café \n ÑAM  42 ") == "Café ÑAM 42" and ProjectsS.clean_name(" \t") == ""
		and ProjectsS.clean_name("x".repeat(80)).length() == ProjectsS.NAME_MAX, "names are trimmed and kept short",
		ProjectsS.clean_name("  Café \n ÑAM  42 "))
	var id := ProjectsS.open_id
	_ok(ProjectsS.rename(id, "Café / Süd: 1") and ProjectsS.open_name == "Café / Süd: 1", "Rename, with signs no folder name takes")
	ProjectsS.start()
	_ok(ProjectsS.open_id == id and ProjectsS.open_name == "Café / Süd: 1" and _load("warp.cfg") == "B2", "… is there at the next start")
	var other := _id_of("My project")
	_ok(ProjectsS.rename(other, "First") and ProjectsS.open_name == "Café / Süd: 1" and _names().has("First"), "… of a project that is not open")


# 5 ─────────────────────────────────────────────────────────────────────────
func _check_delete() -> void:
	var st: Node = root.get_node("Storage")
	var id := _id_of("First")
	var image := "mask_987654321.png"
	_put(ProjectsS.folder(id).path_join("regions.cfg"), "[raster_mask]\npath=\"user://masks/%s\"\n" % image)
	_put(HOME.path_join("clips/a.mp4"), "clip")
	st._mask_refs = ""
	_ok(st._mask_in_use(image), "a mask image only another project uses is in use")
	_ok(not ProjectsS.delete(ProjectsS.open_id) and ProjectsS.list().size() == 2, "the open project can't be deleted")
	_ok(ProjectsS.delete(id) and _names() == ["Café / Süd: 1"] and not DirAccess.dir_exists_absolute(ProjectsS.folder(id)),
		"Delete removes the project", str(_names()))
	_ok(_text(HOME.path_join("clips/a.mp4")) == "clip" and _load("warp.cfg") == "B2", "… and no clip, and nothing of the open one")
	st._mask_refs = ""
	_ok(not st._mask_in_use(image), "… after which its mask image is free to go")
	st._mask_refs = ""
	_put(ProjectsS.folder(".old-p9").path_join("settings.cfg"), "[t]")
	ProjectsS.start()
	_ok(ProjectsS.list().size() == 1 and not DirAccess.dir_exists_absolute(ProjectsS.folder(".old-p9")), "a Delete cut short is finished at the next start")


# 6 ─────────────────────────────────────────────────────────────────────────
func _check_no_room() -> void:
	_fresh()
	ProjectsS.start()
	_save("warp.cfg", "A")
	ProjectsS.save_as("B")
	var a := _id_of("My project")
	var b := ProjectsS.open_id
	# A folder in the way of the temp file: that write fails like on a full phone.
	var wall := SafeFileS.at("user://warp.cfg") + ".tmp"
	DirAccess.make_dir_recursive_absolute(wall)
	_save("warp.cfg", "B")
	_ok(not ProjectsS.save(), "Save says when it can't")
	_ok(not ProjectsS.save_as("C") and ProjectsS.open_id == b and ProjectsS.list().size() == 2, "Save As then makes nothing")
	_ok(not ProjectsS.open_at_next_start(a), "Open then refuses")
	DirAccess.remove_absolute(wall)
	_ok(ProjectsS.save() and _load("warp.cfg") == "B", "with room again it saves")
	wall = ProjectsS.folder(a).path_join("project.cfg.tmp")
	DirAccess.make_dir_recursive_absolute(wall)
	_ok(not ProjectsS.open_at_next_start(a), "Open refuses when its own write fails")
	DirAccess.remove_absolute(wall)
	SafeFileS.flush()
	ProjectsS.start()
	_ok(ProjectsS.open_id == b, "… and does not happen later on its own", ProjectsS.open_name)
	while SafeFileS.take_notice() != "":
		pass


# 7 ─────────────────────────────────────────────────────────────────────────
func _check_setup_zip() -> void:
	var st: Node = root.get_node("Storage")
	var plugin := FakePlugin.new()
	var had: Object = st._plugin
	st._plugin = plugin
	_ok(st.save_setup(), "SAVE SETUP")
	st._plugin = had
	var paths := {}
	for f: Dictionary in JSON.parse_string(plugin.files):
		paths[f.name] = f.path
	_ok(paths.get("warp.cfg", "") == ProjectSettings.globalize_path(SafeFileS.project_dir.path_join("warp.cfg")),
		"… zips the open project's files", str(paths.keys()))

	var a := _id_of("My project")
	_put(st.RESTORE_STAGE.path_join("warp.cfg"), "[t]\nv=\"zip\"\n")
	_put(st.RESTORE_STAGE.path_join("sequences/slot_2.tres"), "[gd_resource type=\"Resource\" format=3]\n\n[resource]\nlabel = \"zip\"\n")
	_put(st.RESTORE_STAGE.path_join(".complete"), "2")
	var missing: bool = st._clips_missing
	st._apply_restore_stage()
	st._clips_missing = missing
	var seq := ConfigFile.new()
	SafeFileS.load_cfg(seq, "user://sequences/slot_2.tres")
	_ok(_load("warp.cfg") == "zip" and seq.get_value("resource", "label", "") == "zip", "RESTORE SETUP lands in the open project")
	_ok(_text(ProjectsS.folder(a).path_join("warp.cfg")).contains("\"A\""), "… and in no other")


class FakePlugin:
	var files := ""

	func saveSetup(_name: String, json: String) -> void:
		files = json


# 8 ─────────────────────────────────────────────────────────────────────────
## A real Main on the open project, booted (the deck has the demo clips).
func _boot() -> Node:
	var main: Node = (load("res://scenes/Main.tscn") as PackedScene).instantiate()
	# The same script, but a restart only says so: a real one would end this check.
	var stays := GDScript.new()
	stays.source_code = """extends "res://scripts/pipeline.gd"
var restarted := ""
func _restart(why: String) -> void:
	_settings_dirty = true
	_save_all()
	restarted = why
"""
	stays.reload()
	main.set_script(stays)
	main._tour_seen = true
	root.add_child(main)
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 15000 and (main.clip_engine.clips.size() < 4
			or (main._lane_b_armed and main._clip_engine_b.clips.is_empty())):
		await process_frame
	for i in 6:
		await process_frame
	return main


## Gone with nothing saved on the way out, like a force-stop.
func _kill(main: Node) -> void:
	root.remove_child(main)
	main.queue_free()
	for i in 4:
		await process_frame


func _notices() -> PackedStringArray:
	var out: PackedStringArray = []
	while true:
		var n: String = SafeFileS.take_notice()
		if n == "":
			return out
		out.append(n)
	return out


func _check_missing_clips() -> void:
	_fresh()
	ProjectsS.start()
	_notices()
	var tri := PackedVector2Array([Vector2(0.1, 0.1), Vector2(0.3, 0.1), Vector2(0.2, 0.4)])
	var cfg := ConfigFile.new()
	cfg.set_value("deck", "clip", 2)
	cfg.set_value("deck", "clip_key", "gone_a.mp4")
	cfg.set_value("seq", "lane_b_armed", true)
	cfg.set_value("seq", "lane_b_clip_key", "set/gone_b.mp4")
	SafeFileS.save_cfg(cfg, "user://settings.cfg")
	var ids: Array[String] = ["%08x" % "gone_a.mp4".hash(), "%08x" % "gone_c.mp4".hash()]
	var seq := Sequence.new()
	seq.from_array(ids)
	seq.save_file("user://sequence.tres")
	cfg = ConfigFile.new()
	cfg.set_value("regions", "count", 1)
	cfg.set_value("region_0", "points", tri)
	cfg.set_value("region_0", "clip", "gone_d.mp4")
	cfg.set_value("region_0", "clips", PackedStringArray(["gone_d.mp4", "gone_a.mp4"]))
	SafeFileS.save_cfg(cfg, "user://regions.cfg")
	SafeFileS.flush()

	var main: Node = await _boot()
	var a: Node = main.clip_engine
	var b: Node = main._clip_engine_b
	_ok(a.clips.size() >= 4 and a.current_index == -1 and b.current_index == -1, "both lanes whose clip is gone stay empty",
		"%d / %d of %d clips" % [a.current_index, b.current_index, a.clips.size()])
	var said := _notices()
	_ok(said == PackedStringArray(["4 CLIPS MISSING — LANES A + B EMPTY"]), "one line says so", str(said))
	_ok(main._lbl_clip.text == "MISSING · gone_a.mp4", "the bottom bar names lane A's", main._lbl_clip.text)
	_ok(a.cued_index() == 0 and main._region_comp.region_count() == 1, "the next clip is ready, the mask is there", str(a.cued_index()))
	# Everything that asks which clip is on, with none on.
	for mode in main.MODE_NAMES.size():
		main._set_mode(mode)
		main._advance_sequence_to(1)
		a.swap()
		a.random_live_index()
		await process_frame
	main._set_lane_a_auto(true)
	main._rescan()
	main._push_clip_to_hdmi(a.current_index)
	main._settings_dirty = true
	main._masks_clock.touch()
	main._save_all()
	_ok(a.current_index == -1 and _notices().is_empty(), "modes, AUTO and RESCAN leave it empty, with no second notice")
	await _kill(main)
	cfg = ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	var masks := ConfigFile.new()
	SafeFileS.load_cfg(masks, "user://regions.cfg")
	_ok(cfg.get_value("deck", "clip_key") == "gone_a.mp4" and cfg.get_value("seq", "lane_b_clip_key") == "set/gone_b.mp4"
		and masks.get_value("region_0", "clips") == PackedStringArray(["gone_d.mp4", "gone_a.mp4"])
		and Sequence.load_file("user://sequence.tres").to_array() == ids, "saving it forgets none of the missing clips")

	main = await _boot()
	a = main.clip_engine
	a.play_index(a.clips.size() - 1)
	_ok(a.current_index == a.clips.size() - 1, "a clip that is there plays in the empty lane")
	main._save_all()
	cfg = ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	_ok(cfg.get_value("deck", "clip_key") == a.clips[a.current_index].get_file(), "… and is the one that is remembered")
	await _kill(main)
	_notices()


# 9 ─────────────────────────────────────────────────────────────────────────
func _dialog(main: Node) -> M8Dialog:
	for d: Node in main._chrome_layer.get_children():
		if d is M8Dialog and not d.is_queued_for_deletion():
			return d
	return null


func _tap(d: M8Dialog, row: int) -> void:
	d.rows()[row].pressed.emit()


class FakeHdmi:
	var info := "all=[0:Built-in Screen] presentation=[]"

	func getDisplayInfo() -> String:
		return info

	func setSourceTexture(_id: int, _w: int, _h: int) -> void:
		pass


func _check_menu() -> void:
	_fresh()
	ProjectsS.start()
	var main: Node = await _boot()
	var cell: Label = main._cell_project[1]
	_ok(cell.text == "MY PROJECT", "the top bar shows the open project", cell.text)
	main._open_project_menu()
	var d := _dialog(main)
	_ok(d.rows().size() == 5 and d.rows()[2].disabled and d.rows()[4].disabled and not d.rows()[0].disabled,
		"with one project there is nothing to OPEN or DELETE")
	_tap(d, 0)
	_ok(main.status.text == "SAVED — MY PROJECT", "SAVE says so", main.status.text)

	main._open_project_menu()
	_tap(_dialog(main), 1)
	d = _dialog(main)
	_ok(d._field.text == "My project 2" and d._field.virtual_keyboard_type == LineEdit.KEYBOARD_TYPE_DEFAULT,
		"SAVE AS proposes a free name, with a letter keyboard", d._field.text)
	d._field.text = " my PROJECT "
	d._accept()
	d = _dialog(main)
	_ok(ProjectsS.list().size() == 1 and d != null and d._body_lbl.text.contains("ALREADY"), "a name that is taken is asked again",
		d._body_lbl.text if d != null else "")
	d._field.text = "Venue B"
	d._accept()
	_ok(ProjectsS.open_name == "Venue B" and cell.text == "VENUE B" and _dialog(main) == null, "SAVE AS goes on in the copy")
	_ok(main.is_inside_tree() and main.clip_engine.current_index == 0, "… with no restart, the deck still on its clip")

	main._ask_rename()
	d = _dialog(main)
	d._field.text = "VENUE b"
	d._accept()
	_ok(cell.text == "VENUE B" and _names() == ["VENUE b", "My project"], "RENAME", str(_names()))

	main._open_project_menu()
	_tap(_dialog(main), 2)
	d = _dialog(main)
	var day := RegEx.create_from_string("^MY PROJECT · \\d{1,2} [A-Z]{3} 20\\d\\d \\d\\d:\\d\\d$")
	_ok(d.rows().size() == 2 and d.rows()[0].disabled and d.rows()[0].text == "▶ VENUE B · OPEN NOW"
		and day.search(d.rows()[1].text) != null, "OPEN lists name and date, the open one marked", d.rows()[1].text)
	d.dismiss()
	var noon := int(Time.get_unix_time_from_datetime_string("2026-01-05T12:00:00"))
	_ok(main._day_and_time(noon - int(Time.get_time_zone_from_system().bias) * 60) == "5 JAN 2026 12:00",
		"dates are in the phone's time zone")

	# Something is connected: a question first. (Without one OPEN restarts at
	# once, which would restart this check too: only the outputs are looked at.)
	main._ddp_enabled = false
	_ok(main._live_outputs().is_empty(), "nothing connected: no question", str(main._live_outputs()))
	var hdmi := FakeHdmi.new()
	main._hdmi = hdmi
	_ok(main._live_outputs().is_empty(), "a phone with only its own screen: no question")
	hdmi.info = "all=[0:Built-in Screen; 2:HDMI Screen] presentation=[2:HDMI Screen]"
	main._ddp_enabled = true
	_ok(main._live_outputs() == PackedStringArray(["HDMI", "the LED panel"]), "a projector and the LED panel are seen",
		str(main._live_outputs()))
	main._ddp_enabled = false
	main._pick_project_to_open()
	_tap(_dialog(main), 1)
	d = _dialog(main)
	_ok(d != null and d._title_lbl.text == "OPEN MY PROJECT" and d._body_lbl.text.contains("HDMI"), "OPEN with HDMI connected asks first",
		d._body_lbl.text if d != null else "")
	d.dismiss()
	ProjectsS.start()
	_ok(ProjectsS.open_name == "VENUE b", "CANCEL opens nothing")
	main._hdmi = null
	main._rec_active = true
	main._pick_project_to_open()
	_ok(_dialog(main) == null and main.status.text == "STOP REC FIRST", "OPEN waits for a recording")
	main._rec_active = false

	main._open_project_menu()
	_tap(_dialog(main), 4)
	_tap(_dialog(main), 1)
	_ok(ProjectsS.list().size() == 2, "DELETE asks once more")
	_dialog(main)._accept()
	_ok(_names() == ["VENUE b"] and main.status.text == "DELETED — MY PROJECT", "… and deletes", str(_names()))
	await _kill(main)
	_notices()


# 10 ────────────────────────────────────────────────────────────────────────
## A project's settings.cfg as another phone, or an older version, left it.
func _write_settings(id: String, osc_in: bool, device: String, out_targets: String) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("deck", "ui_flip", device == "Venue")
	cfg.set_value("deck", "display_mode", 1 if device == "Venue" else 0)
	cfg.set_value("osc", "enabled", osc_in)
	cfg.set_value("osc", "out_targets", out_targets)
	cfg.set_value("link", "name", device)
	cfg.set_value("link", "peer_alpha", {device: 0.5})
	cfg.set_value("ddp", "target_ip", "10.0.0.7" if device == "Venue" else "10.0.0.8")
	cfg.set_value("receivers", "rx", {device: {"mode": "1080p30", "offset": 40}})
	SafeFileS.save_cfg(cfg, ProjectsS.folder(id).path_join("settings.cfg"), true)


func _phone(section: String, key: String) -> Variant:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, HOME.path_join("phone.cfg"))
	return cfg.get_value(section, key, null)


func _in_file(id: String, section: String, key: String) -> bool:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, ProjectsS.folder(id).path_join("settings.cfg"))
	return cfg.has_section_key(section, key)


func _check_phone_settings() -> void:
	# The first launch: this phone's own settings leave the setup.
	_fresh()
	_put(HOME.path_join("settings.cfg"), "[osc]\nenabled=true\nport=4855\n[link]\nname=\"Stage left\"\nrole=\"cam\"\n"
		+ "[receivers]\nrx={\"tv1\": {\"offset\": 12}}\ndelay_ms=150\n")
	ProjectsS.start()
	_ok(_phone("osc", "enabled") == true and _phone("link", "name") == "Stage left" and _phone("receivers", "delay_ms") == 150
		and _phone("link", "role") == null and _phone("osc", "port") == null,
		"the first launch keeps OSC in, the device name and the receivers for the phone, and only those")
	var first := ProjectsS.open_id
	ProjectsS.save_as("Venue")
	var venue := ProjectsS.open_id
	# Both files claim it all, as a restored or hand-copied one can.
	_write_settings(first, true, "Someone else", "10.0.0.1:9000")
	_write_settings(venue, true, "Venue", "10.0.0.2:9000")
	ProjectsS.start()

	var pro: bool = root.get_node("Features").OSC
	var main: Node = await _boot()
	_ok(main._osc_enabled and (not pro or main._osc != null) and main._link_name == "Stage left",
		"a start without OPEN leaves OSC in and the name as the phone had them", "%s, %s" % [main._osc_enabled, main._link_name])
	_ok(main._osc_out_targets == "10.0.0.2:9000" and main._ddp_target_ip == "10.0.0.7" and main._ui_flipped and main._display_mode == 1
		and main._peer_alpha.has("Venue"), "the venue's own settings come with the project")
	main._save_project()
	_ok(not _in_file(venue, "osc", "enabled") and not _in_file(venue, "link", "name") and not _in_file(venue, "receivers", "rx")
		and _in_file(venue, "osc", "out_targets"), "a save leaves nothing of the phone in the project")
	var rx: Variant = _phone("receivers", "rx")
	_ok(rx is Dictionary and rx.has("tv1") and rx.size() == 1, "… and the project's receivers never reach the phone", str(rx))

	# OPEN, from the menu to the restart, of a project saved with OSC in on.
	main._pick_project_to_open()
	_ok(_dialog(main)._body_lbl.text.contains("OSC IN WILL BE OFF") == pro, "the OPEN box says so when there is OSC to lose",
		_dialog(main)._body_lbl.text)
	_tap(_dialog(main), 1)
	_ok(main.restarted == "project %s" % first, "OPEN restarts at once with nothing connected", main.restarted)
	_ok(_phone("osc", "enabled") == false, "OSC in is saved as off, also after the last save on the way out")
	await _kill(main)
	ProjectsS.start()
	main = await _boot()
	_ok(ProjectsS.open_id == first and not main._osc_enabled and main._osc == null,
		"a project saved with OSC in ON opens with it OFF", "%s, listener %s" % [main._osc_enabled, main._osc])
	_ok(main._link_name == "Stage left" and main._osc_out_targets == "10.0.0.1:9000" and not main._ui_flipped,
		"… under this phone's name, with that project's venue settings", main._link_name)
	await _kill(main)
	ProjectsS.start()
	main = await _boot()
	_ok(not main._osc_enabled, "still off after a force-stop")

	# Switched on again it is on for good, until the next OPEN.
	main._osc_enabled = true
	main._save_project()
	main._ask_save_as()
	_dialog(main)._field.text = "Copy"
	_dialog(main)._accept()
	await _kill(main)
	ProjectsS.start()
	main = await _boot()
	_ok(ProjectsS.open_name == "Copy" and main._osc_enabled, "SAVE AS is not an OPEN: OSC in stays on")

	# An OPEN that fails changes nothing.
	var wall := ProjectsS.folder(venue).path_join("project.cfg.tmp")
	DirAccess.make_dir_recursive_absolute(wall)
	for p: Dictionary in ProjectsS.list():
		if p.id == venue:
			main._open_project(p)
	_dialog(main).dismiss()
	main._save_all()
	_ok(main.restarted == "" and _phone("osc", "enabled") == true, "an OPEN that fails leaves OSC in on")
	DirAccess.remove_absolute(wall)
	await _kill(main)

	# A setup zip from another phone: its OSC in and its name stay out too.
	_put(root.get_node("Storage").RESTORE_STAGE.path_join("settings.cfg"), "[osc]\nenabled=false\n[link]\nname=\"Zip\"\n[deck]\nbpm=99.0\n")
	_put(root.get_node("Storage").RESTORE_STAGE.path_join(".complete"), "1")
	var missing: bool = root.get_node("Storage")._clips_missing
	root.get_node("Storage")._apply_restore_stage()
	root.get_node("Storage")._clips_missing = missing
	var cfg := ConfigFile.new()
	ProjectsS.load_settings(cfg)
	_ok(cfg.get_value("deck", "bpm") == 99.0 and cfg.get_value("osc", "enabled") == true and cfg.get_value("link", "name") == "Stage left",
		"RESTORE SETUP leaves them alone as well")
	_notices()
