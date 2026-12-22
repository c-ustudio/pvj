extends SceneTree
## Headless check of core/safe_file.gd, the crash-safe saves under user://.
##
##   godot --headless --path <project> --script tools/verify_safe_file.gd
##
##   1. A save leaves a whole file, the previous one as .bak, and no .tmp.
##   2. Torn, empty, zeroed and garbage files fall back to the .bak; the damaged
##      bytes are kept under another name and a later save leaves them alone.
##   3. No good .bak: the load fails, both files are kept, saving works again.
##   4. A missing file is a first run: no notice.
##   5. A kill just before the rename, or during the write, loses nothing.
##   6. Files from older versions load; sections nobody wrote survive.
##   7. Background saves: a queued one is what a load sees; the newest wins.
##   8. A write that can't happen keeps the old file, says so once, retries.
##   9. A save with no load before it never makes a damaged file the .bak.
##      Nor does one that can't be moved aside (held open, on Windows).
##  10. Sequences: round trip, both directions with ResourceSaver/Loader, and
##      a script inside a .tres never runs.
##  11. remove() and adopt().
##  12. Every notice fits the status line of a phone.
##
## Works in user://_vsf, removed again at the end.

const SafeFileS := preload("res://core/safe_file.gd")
const DIR := "user://_vsf"

var _fails: int = 0
var _checks: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	if not cond:
		_fails += 1
	print("%s  %s%s" % ["ok  " if cond else "FAIL", what, ("  — " + detail) if detail != "" else ""])


func _rmrf(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)
	for s in d.get_directories():
		_rmrf(dir.path_join(s))
	DirAccess.remove_absolute(dir)


func _put(path: String, bytes: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()


func _bytes(path: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()


func _cfg(v: int) -> ConfigFile:
	var c := ConfigFile.new()
	c.set_value("deck", "v", v)
	c.set_value("deck", "name", "ÜBER %d" % v)
	c.set_value("warp", "corners", PackedVector2Array([Vector2(0.125, 0.5), Vector2(1, 0.25)]))
	return c


## The value a load of `path` gives, or -1 when it fails.
func _v(path: String) -> int:
	var c := ConfigFile.new()
	return int(c.get_value("deck", "v", -2)) if SafeFileS.load_cfg(c, path) == OK else -1


func _damaged(path: String) -> PackedStringArray:
	var out: PackedStringArray = []
	for f in DirAccess.get_files_at(path.get_base_dir()):
		if f.begins_with(path.get_file() + ".") and f.contains(".damaged-"):
			out.append(path.get_base_dir().path_join(f))
	return out


func _drain_notices() -> PackedStringArray:
	var out: PackedStringArray = []
	while true:
		var n: String = SafeFileS.take_notice()
		if n == "":
			return out
		out.append(n)
	return out


func _run() -> void:
	_rmrf(DIR)
	_drain_notices()

	# 1
	var p := DIR.path_join("settings.cfg")
	SafeFileS.save_cfg(_cfg(1), p, true)
	_ok(_v(p) == 1 and not FileAccess.file_exists(p + ".bak"), "a first save: the file, no .bak yet")
	SafeFileS.save_cfg(_cfg(2), p, true)
	var b := ConfigFile.new()
	_ok(_v(p) == 2 and b.load(p + ".bak") == OK and int(b.get_value("deck", "v")) == 1,
		"the next save keeps the previous one as .bak")
	_ok(not FileAccess.file_exists(p + ".tmp"), "no .tmp is left behind")
	var c := ConfigFile.new()
	SafeFileS.load_cfg(c, p)
	_ok(c.get_value("deck", "name") == "ÜBER 2" and c.get_value("warp", "corners") == _cfg(2).get_value("warp", "corners"),
		"strings and points come back exactly")

	# 2
	var whole := _bytes(p)
	var text := whole.get_string_from_utf8()
	var zeros := PackedByteArray()
	zeros.resize(whole.size())
	var cases := {
		"cut in the middle of a value": whole.slice(0, text.find("ÜBER") + 3),
		"cut at the end of a line (what is left still parses)": text.substr(0, text.find("\nname=") + 1).to_utf8_buffer(),
		"empty": PackedByteArray(),
		"all zeros": zeros,
		"not a config at all": "<<<%%% ]][ = \"".to_utf8_buffer(),
		"junk that Godot parses as an empty config": "junk".to_utf8_buffer(),
	}
	var i := 0
	for what: String in cases:
		i += 1
		var q := DIR.path_join("c%d/settings.cfg" % i)
		SafeFileS.save_cfg(_cfg(1), q, true)
		SafeFileS.save_cfg(_cfg(2), q, true)
		_put(q, cases[what])
		_ok(_v(q) == 1, "%s: the .bak is loaded" % what, str(_v(q)))
		var kept := _damaged(q)
		_ok(kept.size() == 1 and _bytes(kept[0]) == cases[what], "… and the damaged file is kept as it was", str(kept))
		var said := _drain_notices()
		_ok(said.size() == 1 and said[0] == "SETTINGS DAMAGED — GOOD COPY RESTORED", "… with one notice", str(said))
		SafeFileS.save_cfg(_cfg(3), q, true)
		SafeFileS.save_cfg(_cfg(4), q, true)
		_ok(_v(q) == 4 and _damaged(q).size() == 1 and _bytes(kept[0]) == cases[what], "… also after more saves")

	# 3
	p = DIR.path_join("both/regions.cfg")
	SafeFileS.save_cfg(_cfg(1), p, true)
	SafeFileS.save_cfg(_cfg(2), p, true)
	_put(p, "[deck\nv=".to_utf8_buffer())
	_put(p + ".bak", PackedByteArray())
	c = ConfigFile.new()
	_ok(SafeFileS.load_cfg(c, p) == ERR_FILE_CORRUPT and c.get_sections().is_empty(), "file and .bak both damaged: defaults, nothing half-read")
	var both := _damaged(p)
	both.append_array(_damaged(p + ".bak"))
	_ok(_damaged(p).size() == 2 and not FileAccess.file_exists(p) and not FileAccess.file_exists(p + ".bak"),
		"… both set aside, neither deleted", str(both))
	var notes := _drain_notices()
	_ok(notes.size() == 1 and notes[0] == "MASKS DAMAGED — STARTED FRESH, FILE KEPT", "… with one notice", str(notes))
	SafeFileS.save_cfg(_cfg(9), p, true)
	_ok(_v(p) == 9 and _damaged(p).size() == 2, "… and saving works again, beside them")

	# 4
	c = ConfigFile.new()
	_ok(SafeFileS.load_cfg(c, DIR.path_join("never.cfg")) == ERR_FILE_NOT_FOUND and _drain_notices().is_empty()
		and not SafeFileS.exists(DIR.path_join("never.cfg")), "a missing file is a first run: no notice")

	# 5
	p = DIR.path_join("kill/warp.cfg")
	SafeFileS.save_cfg(_cfg(1), p, true)
	SafeFileS.save_cfg(_cfg(2), p, true)
	DirAccess.rename_absolute(p, p + ".tmp")   # a whole .tmp, no file, and the older .bak
	_ok(_v(p) == 2 and FileAccess.file_exists(p) and _drain_notices().is_empty(), "killed just before the rename: the new save is picked up", str(_v(p)))
	SafeFileS.save_cfg(_cfg(3), p, true)
	_put(p + ".tmp", _bytes(p).slice(0, 30))   # killed while writing the .tmp
	_ok(_v(p) == 3 and _drain_notices().is_empty(), "killed during the write: the old file is untouched")
	DirAccess.remove_absolute(p)
	_ok(_v(p) == 2 and _drain_notices().size() == 1, "no file and half a .tmp: the .bak", str(_v(p)))

	# 6
	p = DIR.path_join("old/settings.cfg")
	_put(p, "[deck]\n\nv=5\n\n[triggers]\n\nwave=\"osc:/x 0.5\"\n\n[receivers]\n\ndelay_ms=120\n".to_utf8_buffer())
	c = ConfigFile.new()
	_ok(SafeFileS.load_cfg(c, p) == OK and int(c.get_value("deck", "v")) == 5, "a file from an older version loads")
	c.set_value("deck", "v", 6)
	SafeFileS.save_cfg(c, p, true)
	_put(p, "torn".to_utf8_buffer())   # now also through a .bak restore: .bak = the old version's file
	c = ConfigFile.new()
	SafeFileS.load_cfg(c, p)
	c.set_value("deck", "v", 7)
	SafeFileS.save_cfg(c, p, true)
	c = ConfigFile.new()
	_ok(SafeFileS.load_cfg(c, p) == OK and int(c.get_value("deck", "v")) == 7 and c.get_value("triggers", "wave") == "osc:/x 0.5"
		and int(c.get_value("receivers", "delay_ms")) == 120, "sections the saver doesn't know survive, through a .bak restore too")
	_drain_notices()

	# 7
	p = DIR.path_join("bg/playlist.cfg")
	for n in 50:
		SafeFileS.save_cfg(_cfg(n), p)
		if _v(p) != n:
			_ok(false, "a queued save is what a load sees", "%d, not %d" % [_v(p), n])
			break
	_ok(_v(p) == 49, "50 quick background saves: a load always sees the newest")
	var t0 := Time.get_ticks_msec()
	while (SafeFileS._task != -1 or not SafeFileS._queue.is_empty()) and Time.get_ticks_msec() - t0 < 5000:
		SafeFileS.tick()
		await process_frame
	b = ConfigFile.new()
	_ok(b.load(p) == OK and int(b.get_value("deck", "v")) == 49, "… and the newest is what reaches the disk", "%d ms" % (Time.get_ticks_msec() - t0))

	# 8 (the folder's name is taken by a file, so nothing can be written in it)
	p = DIR.path_join("full/sequence.tres")
	_put(DIR.path_join("full"), "x".to_utf8_buffer())
	SafeFileS.save_text("[resource]\nlabel = \"kept\"", p, true)
	SafeFileS.flush()
	notes = _drain_notices()
	_ok(notes.size() == 1 and notes[0] == "SEQ A NOT SAVED — IS THE PHONE FULL?", "a save that can't be written says so, once", str(notes))
	_ok(Sequence.load_file(p) != null and Sequence.load_file(p).label == "kept", "… and is still what a load sees")
	DirAccess.remove_absolute(DIR.path_join("full"))
	SafeFileS._retry_at = 0
	t0 = Time.get_ticks_msec()
	while not FileAccess.file_exists(p) and Time.get_ticks_msec() - t0 < 5000:
		SafeFileS.tick()
		await process_frame
	SafeFileS.flush()
	_ok(FileAccess.file_exists(p) and SafeFileS._queue.is_empty() and _drain_notices().is_empty(), "… and is written once there is room")

	# 9
	p = DIR.path_join("blind/calibration.cfg")
	_put(p, "[calib\n".to_utf8_buffer())
	SafeFileS.save_cfg(_cfg(1), p, true)
	_ok(_v(p) == 1 and _damaged(p).size() == 1 and not FileAccess.file_exists(p + ".bak"),
		"a save with no load first sets a damaged file aside, never as the .bak")
	_drain_notices()
	p = DIR.path_join("held/warp.cfg")
	SafeFileS.save_cfg(_cfg(1), p, true)
	SafeFileS.save_cfg(_cfg(2), p, true)
	SafeFileS._good.erase(p)             # as after a restart
	_put(p, "[warp\n".to_utf8_buffer())
	var hold := FileAccess.open(p, FileAccess.READ)
	_ok(_v(p) == 1, "a damaged file that can't be moved: the .bak is loaded all the same")
	SafeFileS.save_cfg(_cfg(3), p, true)
	hold.close()
	var held := _bytes(p) == "[warp\n".to_utf8_buffer()
	for f in _damaged(p):
		held = held or _bytes(f) == "[warp\n".to_utf8_buffer()
	_ok(held, "… and a save leaves the damaged bytes alone", str(_damaged(p)))
	_ok(_v(p) == 3, "… while the new state is kept until it can be written")
	SafeFileS.flush()
	_ok(_v(p) == 3 and SafeFileS._queue.is_empty() and _damaged(p).size() == 1, "… which it is, once the file lets go")
	_drain_notices()

	# 10
	p = DIR.path_join("sequences/slot_3.tres")
	var s := Sequence.new()
	s.entries = ["0a1b2c3d", "ffffffff", "0a1b2c3d"]
	s.label = "Warm \"up\" ñ"
	s.save_file(p)
	SafeFileS.flush()
	var r := Sequence.load_file(p)
	_ok(r != null and r.entries == s.entries and r.label == s.label, "a sequence comes back as it was")
	var old := ResourceLoader.load(p, "", ResourceLoader.CACHE_MODE_IGNORE) as Sequence
	_ok(old != null and old.entries == s.entries and old.label == s.label, "… and an older version's ResourceLoader reads the file")
	var p2 := DIR.path_join("sequences/slot_4.tres")
	ResourceSaver.save(s, p2)
	r = Sequence.load_file(p2)
	_ok(r != null and r.entries == s.entries and r.label == s.label, "a slot an older version saved loads")
	Sequence.new().save_file(p2)
	SafeFileS.flush()
	_ok(Sequence.load_file(p2) != null and Sequence.load_file(p2).is_empty(), "an empty sequence is a sequence")
	_put(p2, _bytes(p2).slice(0, 60))
	r = Sequence.load_file(p2)
	_ok(r != null and r.entries == s.entries and _drain_notices() == PackedStringArray(["SLOT 4 DAMAGED — GOOD COPY RESTORED"]),
		"a torn slot falls back to its .bak")
	var evil := DIR.path_join("sequences/slot_5.tres")
	_put(evil, ("[gd_resource type=\"Resource\" load_steps=2 format=3]\n\n[sub_resource type=\"GDScript\" id=\"1\"]\n"
		+ "script/source = \"extends Resource\nfunc _init():\n\tEngine.set_meta(&\\\"vsf_ran\\\", true)\n\"\n\n"
		+ "[resource]\nscript = SubResource(\"1\")\nentries = [\"aa\"]\n").to_utf8_buffer())
	r = Sequence.load_file(evil)
	_ok(r != null and r.entries == ["aa"] and not Engine.has_meta(&"vsf_ran"), "a script inside a .tres is never run")

	# 11
	SafeFileS.remove(p)
	_ok(not SafeFileS.exists(p) and _drain_notices().is_empty(), "remove() takes the .bak too: a cleared slot stays cleared")
	p = DIR.path_join("adopt/warp.cfg")
	SafeFileS.save_cfg(_cfg(1), p, true)
	_put(DIR.path_join("stage/warp.cfg"), "[deck]\nv=8\n".to_utf8_buffer())
	_ok(SafeFileS.adopt(DIR.path_join("stage/warp.cfg"), p) == OK and _v(p) == 8, "adopt() puts a restored file in place")
	_put(p, PackedByteArray())
	_ok(_v(p) == 1, "… with what was there as the .bak")
	_drain_notices()

	# 12
	var longest := ""
	for f: String in SafeFileS.NAMES:
		_put(DIR.path_join("len").path_join(f), "[half".to_utf8_buffer())
		SafeFileS.load_cfg(ConfigFile.new(), DIR.path_join("len").path_join(f))
		var line := "".join(_drain_notices())
		longest = line if line.length() > longest.length() else longest
	_ok(longest != "" and longest.length() <= 45, "every notice fits the status line", "%d: %s" % [longest.length(), longest])

	_rmrf(DIR)
	print("verify_safe_file: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)
