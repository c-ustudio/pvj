extends RefCounted
## Crash-safe saves for the small text files under user:// (settings, playlist,
## sequences, masks, warp, keystone, storage). No class_name, like
## core/storage.gd: `const SafeFileS := preload("res://core/safe_file.gd")`
## also works for scripts compiled under --script.
##
## WRITE  text → <file>.tmp → fsync → <file> copied to <file>.bak → .tmp renamed
##        over <file>. A kill at any point leaves the old file or the new one.
## LOAD   a file that is empty, torn or won't parse is renamed to
##        <file>.damaged-<time> (never deleted, never written over) and the
##        .bak takes its place; with no good .bak either, the load fails and
##        the caller keeps its defaults. Either way one notice line waits in
##        take_notice() for the deck to flash.
## MERGE  callers load, set their keys and save, so sections they don't know
##        survive (load_cfg sees a save that is still queued).
##
## save_cfg() builds the text on the calling thread and writes it on a
## WorkerThreadPool thread, one task at a time; Storage._process ticks it.
## `wait` (or flush()) writes before returning: pause, quit, restart.
##
## A sequence .tres goes through here too, as a config with one [resource]
## section: it is the same text syntax, and reading it as data never loads a
## resource. See Sequence.load_file().
##
## PROJECTS (core/projects.gd): while one is open, the setup files are in its
## folder. Callers keep naming them "user://settings.cfg": at() finds the file.

const BAK := ".bak"
const TMP := ".tmp"
## First and last line of every file written here, as comments. A file with the
## first and not the last was cut short, even where the rest still parses. A
## file with neither is from an older version and only has to parse.
const HEAD := "; pvj-file 1"
const TAIL := "; pvj-end"
const RETRY_MS := 10000   ## after a failed write (a full phone), try again this often
## What the notices call each file. Short: the status line is large, and about
## 45 characters is all that fits beside the meters on a 20:9 phone.
const NAMES := {"settings.cfg": "SETTINGS", "phone.cfg": "PHONE CFG", "playlist.cfg": "CLIP ORDER", "sequence.tres": "SEQ A",
	"sequence_b.tres": "SEQ B", "regions.cfg": "MASKS", "warp.cfg": "WARP",
	"calibration.cfg": "KEYSTONE", "storage.cfg": "LIBRARY"}

## fsync(absolute path of a file or folder) → bool. Storage points it at the
## Android plugin; Godot has none, so elsewhere a save survives a killed app
## but not a power cut.
static var sync_file: Callable = Callable()

## What makes up a setup, by its name in user://. storage.cfg is not in it: which
## library this phone uses is not part of a project.
const SETUP := ["settings.cfg", "playlist.cfg", "sequence.tres", "sequence_b.tres", "regions.cfg",
	"warp.cfg", "calibration.cfg", "sequences", "mask_sets"]
## The open project's folder; "" = none, the setup files are in user:// itself.
static var project_dir: String = ""

static var _mx := Mutex.new()          ## guards everything below: main thread + the write task
static var _queue: Dictionary = {}     ## path → text waiting to be written
static var _writing: Dictionary = {}   ## path → text the task is writing now
static var _good: Dictionary = {}      ## path → true: read or written whole in this run
static var _notices: PackedStringArray = []
static var _failed: Dictionary = {}    ## path → true: its last write failed (one notice, not one per retry)
static var _task: int = -1
static var _retry_at: int = 0


# --- callers ---------------------------------------------------------------

## Where a setup file really is: "user://warp.cfg" → the open project's. Any
## other path (storage.cfg, a full path into a project) comes back as it is.
static func at(path: String) -> String:
	if project_dir == "" or not path.begins_with("user://"):
		return path
	var rel := path.trim_prefix("user://")
	return project_dir.path_join(rel) if rel.get_slice("/", 0) in SETUP else path


## Fills `cfg` (pass a new one) from `path`: OK, ERR_FILE_NOT_FOUND (nothing
## saved yet), or ERR_FILE_CORRUPT (nothing readable; the file was set aside).
static func load_cfg(cfg: ConfigFile, path: String) -> Error:
	path = at(path)
	_mx.lock()
	var pending: Variant = _queue.get(path, _writing.get(path))
	_mx.unlock()
	if pending != null:
		return _parse(cfg, path, str(pending))
	return _settle(cfg, path)


static func save_cfg(cfg: ConfigFile, path: String, wait: bool = false) -> void:
	save_text(cfg.encode_to_text(), path, wait)


static func save_text(text: String, path: String, wait: bool = false) -> void:
	path = at(path)
	_mx.lock()
	_queue[path] = "%s\n%s\n%s\n" % [HEAD, text, TAIL]
	_mx.unlock()
	if wait:
		flush()
	elif _task == -1:
		_task = WorkerThreadPool.add_task(_write_queued, false, "PVJ save")


## True when `path` holds something to load (a queued save counts).
static func exists(path: String) -> bool:
	return load_cfg(ConfigFile.new(), path) == OK


## Deletes a saved file on purpose (CLEAR SLOT), with its .bak: a .bak left
## behind would bring the file back at the next load.
static func remove(path: String) -> void:
	path = at(path)
	flush()
	for p: String in [path, path + BAK, path + TMP]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)


## Moves `src` over `path` (RESTORE SETUP), keeping what was there as the .bak.
static func adopt(src: String, path: String) -> Error:
	path = at(path)
	flush()
	_settle(ConfigFile.new(), path)   # a damaged one is set aside, not made the .bak
	if FileAccess.file_exists(path):
		var err := DirAccess.rename_absolute(path, path + BAK)
		if err != OK:
			return err
	_mx.lock()
	_good.erase(path)
	_mx.unlock()
	return DirAccess.rename_absolute(src, path)


## Writes everything queued before returning. False = something could not be
## written (it stays queued, and tick() tries again). Main thread only.
static func flush() -> bool:
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	_write_queued()
	return _queue.is_empty()


## After a flush: a save of `path` that could not be written is given up instead
## of tried again. True = there was one.
static func give_up(path: String) -> bool:
	_mx.lock()
	var was := _queue.erase(at(path))
	_mx.unlock()
	return was


## Once a frame (Storage._process): closes a finished task, starts the next.
static func tick() -> void:
	if _task != -1 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if _task == -1 and not _queue.is_empty() and Time.get_ticks_msec() >= _retry_at:
		_task = WorkerThreadPool.add_task(_write_queued, false, "PVJ save")


## The next line to show the performer, "" = none.
static func take_notice() -> String:
	if _notices.is_empty():
		return ""
	_mx.lock()
	var n := _notices[0]
	_notices.remove_at(0)
	_mx.unlock()
	return n


# --- writing (the task, or flush on the main thread; never both) -----------

static func _write_queued() -> void:
	var tried := {}
	while true:
		var path := ""
		var text := ""
		_mx.lock()
		for p: String in _queue:
			if not tried.has(p):
				path = p
				text = _queue[p]
				break
		if path != "":
			_queue.erase(path)
			_writing[path] = text
		_mx.unlock()
		if path == "":
			return
		tried[path] = true
		var why := _commit(path, text)
		_mx.lock()
		_writing.erase(path)
		if why == "":
			_failed.erase(path)
		else:
			push_warning("[save] %s: %s" % [path, why])
			if not _queue.has(path):
				_queue[path] = text   # still the newest state: tick() tries again
			_retry_at = Time.get_ticks_msec() + RETRY_MS
			if not _failed.has(path):
				_failed[path] = true
				_notices.append("%s NOT SAVED — IS THE PHONE FULL?" % _name(path))
		_mx.unlock()


## One file, start to finish. "" = saved, else what went wrong (the old file is
## then still there, under its own name or as .bak).
static func _commit(path: String, text: String) -> String:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var tmp := path + TMP
	var bytes := text.to_utf8_buffer()
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return "cannot open the temp file (%s)" % error_string(FileAccess.get_open_error())
	f.store_buffer(bytes)
	f.flush()
	var err := f.get_error()
	f.close()
	if err != OK or _size(tmp) != bytes.size():
		DirAccess.remove_absolute(tmp)
		return "short write (%s)" % error_string(err)
	_sync(tmp)
	# Not read in this run: look before making it the .bak, so a damaged file
	# never pushes out the good copy and is never written over.
	if not _is_good(path):
		_settle(ConfigFile.new(), path, false)
		if FileAccess.file_exists(path) and not _is_good(path):
			return "a damaged file is in the way and can't be moved"
	# A copy, not a rename: `path` is then never missing, not even for a moment.
	if FileAccess.file_exists(path):
		err = DirAccess.copy_absolute(path, path + BAK)
		if err != OK:
			return "cannot keep the old file (%s)" % error_string(err)
	err = DirAccess.rename_absolute(tmp, path)
	if err != OK:
		return "cannot rename the temp file (%s)" % error_string(err)
	_sync(path.get_base_dir())   # the rename itself
	_mx.lock()
	_good[path] = true
	_mx.unlock()
	return ""


static func _sync(path: String) -> void:
	if sync_file.is_valid():
		sync_file.call(ProjectSettings.globalize_path(path))


# --- reading ---------------------------------------------------------------

## Leaves a readable file at `path` if there is any way to, and loads it.
## `use_tmp`: with no file, a complete .tmp is a save killed just before its
## rename (a first save; or Windows, where the rename removes the old file
## first) — newer than the .bak. (Not while that .tmp is being written.)
static func _settle(cfg: ConfigFile, path: String, use_tmp: bool = true) -> Error:
	if use_tmp and not FileAccess.file_exists(path) and FileAccess.file_exists(path + TMP):
		var t: Variant = _read(path + TMP)
		if t != null and str(t).begins_with(HEAD) and _parse(cfg, path, str(t)) == OK:
			DirAccess.rename_absolute(path + TMP, path)
		cfg.clear()
	var lost := false      # something was here, and no longer reads
	var stuck := false     # … and can't be moved: then nothing may be written there
	for p: String in [path, path + BAK]:
		if not FileAccess.file_exists(p):
			continue
		cfg.clear()
		var text: Variant = _read(p)
		if text != null and _parse(cfg, path, str(text)) == OK:
			if p != path:
				if not stuck:
					DirAccess.copy_absolute(p, path)   # the .bak stays the .bak
				note("%s %s — GOOD COPY RESTORED" % [_name(path), "DAMAGED" if lost else "MISSING"])
			_mx.lock()
			if not stuck:
				_good[path] = true
			_mx.unlock()
			return OK
		lost = true
		if not _set_aside(p):
			stuck = true
	cfg.clear()
	if not lost:
		return ERR_FILE_NOT_FOUND
	note("%s DAMAGED — STARTED FRESH, FILE KEPT" % _name(path))
	return ERR_FILE_CORRUPT


static func _is_good(path: String) -> bool:
	_mx.lock()
	var good: bool = _good.has(path)
	_mx.unlock()
	return good


static func _set_aside(path: String) -> bool:
	var to := "%s.damaged-%d" % [path, int(Time.get_unix_time_from_system())]
	while FileAccess.file_exists(to):
		to += "x"
	var err := DirAccess.rename_absolute(path, to)
	push_warning("[save] %s can't be read; kept as %s (%s)" % [path, to.get_file(), error_string(err)])
	return err == OK


## The text, or null for what no save ever leaves behind: an empty file, one
## with NULs (blocks never written before a power cut), one that won't open.
static func _read(path: String) -> Variant:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty() or bytes.has(0):
		return null
	return bytes.get_string_from_utf8()


static func _parse(cfg: ConfigFile, path: String, text: String) -> Error:
	if text.strip_edges() == "" or (text.begins_with(HEAD) and not text.contains("\n" + TAIL)):
		return ERR_FILE_CORRUPT
	if path.get_extension() == "tres":
		# Only the properties: the header and the script line name resources.
		var at := text.find("\n[resource]")
		if at < 0:
			return ERR_FILE_CORRUPT
		var keep: PackedStringArray = []
		for line: String in text.substr(at).split("\n"):
			if not line.begins_with("script = "):
				keep.append(line)
		text = "\n".join(keep)
	var err := cfg.parse(text)
	# ConfigFile takes junk with no "=" in it for a config with nothing in it.
	if err == OK and cfg.get_sections().is_empty() and not text.begins_with(HEAD):
		return ERR_FILE_CORRUPT
	return err


static func _size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else -1


## One more line for the performer, after the ones already waiting (45 characters
## fit). The pipeline adds its own: one queue shows them one at a time.
static func note(line: String) -> void:
	_mx.lock()
	_notices.append(line)
	_mx.unlock()


static func _name(path: String) -> String:
	var f := path.get_file()
	if NAMES.has(f):
		return NAMES[f]
	return f.get_basename().replace("_", " ").to_upper()   # SLOT 3, SET 2
