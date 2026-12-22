extends RefCounted
## Projects: several setups side by side, one of them open. No class_name, like
## core/safe_file.gd: `const ProjectsS := preload("res://core/projects.gd")`.
##
## A project is a folder, user://projects/<id>/, with the setup files that used
## to be in user:// itself (SafeFile.SETUP) and project.cfg: its name, when it
## was last saved, and `opened`, a counter. The highest `opened` is the project
## that is open, so opening one is ONE crash-safe write and making one is ONE
## rename: a kill at any point leaves the old project open or the new one, whole.
##
## The open project is SafeFile.project_dir, so the autosave and every loader
## work on it without knowing. Clips, mask images and storage.cfg belong to the
## phone: all projects share them and deleting a project never touches them.
##
## THE PHONE'S OWN SETTINGS (PHONE, below) are in user://phone.cfg and never part
## of a project: what a project file says about them is not read, and a save
## takes them out of it. OSC IN is off after every OPEN.
##
## Opening another project is for the next start (the caller restarts the app):
## until then the running deck keeps saving into the one it came from.

const SafeFileS := preload("res://core/safe_file.gd")
const INFO := "project.cfg"
const FIRST_NAME := "My project"   ## the setup from before there were projects
const NAME_MAX := 24
const SETTINGS := "user://settings.cfg"
## settings.cfg section → the keys that belong to the phone; [] = all of it.
## [link] name is also what a TV shows for this phone. [receivers] is TV OUT's
## (Pro), one entry per paired TV; the pairing itself is in Android's own store.
## The video link's consent allows are never saved; if they ever are: here.
const PHONE := {"osc": ["enabled"], "link": ["name"], "receivers": []}
## Half-made copies and half-deleted projects: never listed, removed at a start.
const NEW_PREFIX := ".new-"
const OLD_PREFIX := ".old-"

## Where the projects folder is, and the setup from before it. The headless
## checks point it at a scratch folder.
static var home: String = "user://"
static var open_id: String = ""
static var open_name: String = FIRST_NAME


## Before anything reads a setup file (Storage._ready): the project that was
## open last. The first time, the setup in user:// is COPIED into "My project";
## the old files stay where they are, unused.
static func start() -> void:
	SafeFileS.project_dir = ""
	open_id = ""
	open_name = FIRST_NAME
	DirAccess.make_dir_recursive_absolute(folder(""))
	_sweep()
	var last := {}
	for p: Dictionary in list():
		if last.is_empty() or int(p.opened) > int(last.opened):
			last = p
	if not last.is_empty():
		_use(str(last.id), str(last.name))
	elif not _first():
		push_warning("[project] no room for the first project: the setup stays in user://")
	if not SafeFileS.exists(phone_file()):
		# The first launch with projects: this phone's settings are still in the setup.
		var cfg := ConfigFile.new()
		SafeFileS.load_cfg(cfg, SETTINGS)
		SafeFileS.save_cfg(_take_phone_keys(cfg, ConfigFile.new()), phone_file(), true)
	print("[project] open: %s (%s)" % [open_name, open_id if open_id != "" else "user://"])


## Every project, the open one first, then the last saved first:
## {id, name, saved (unix time), opened}.
static func list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for id: String in ids():
		var cfg := ConfigFile.new()
		SafeFileS.load_cfg(cfg, _info(id))   # unreadable: still listed, under its id
		out.append({"id": id, "name": str(cfg.get_value("project", "name", id)),
			"saved": int(cfg.get_value("project", "saved", 0)), "opened": int(cfg.get_value("project", "opened", 0))})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a.id == open_id) != (b.id == open_id):
			return a.id == open_id
		return int(a.saved) > int(b.saved))
	return out


static func ids() -> PackedStringArray:
	var out: PackedStringArray = []
	var d := DirAccess.open(folder(""))
	if d != null:
		for n in d.get_directories():
			if not n.begins_with("."):
				out.append(n)
	return out


static func folder(id: String) -> String:
	return home.path_join("projects").path_join(id)


## SAVE: everything queued is on the disk when this returns true.
static func save() -> bool:
	if not SafeFileS.flush():
		return false
	return open_id == "" or _set_info(open_id, {"saved": _now()})


## SAVE AS: a copy of the open project under `name` (checked with name_problem),
## and from here on the copy is the open one. The original stays as it is now.
static func save_as(name: String) -> bool:
	if not save() or (open_id == "" and not _first()):
		return false
	var id := _create(name, folder(open_id))
	if id != "":
		_use(id, name)
	return id != ""


## OPEN: `id` from the next start on, with OSC IN off: nothing on the network
## drives a show that was just opened. The open project is saved first; false =
## it could not be, and then nothing is opened.
static func open_at_next_start(id: String) -> bool:
	if not id in ids() or not save():
		return false
	var mine := ConfigFile.new()
	SafeFileS.load_cfg(mine, phone_file())
	mine.set_value("osc", "enabled", false)
	SafeFileS.save_cfg(mine, phone_file())
	SafeFileS.flush()
	return not SafeFileS.give_up(phone_file()) and _set_info(id, {"opened": _next_opened()})


static func rename(id: String, name: String) -> bool:
	if not _set_info(id, {"name": name}):
		return false
	if id == open_id:
		open_name = name
	return true


## DELETE: the folder, in one step (a rename), then its files. Not the open one.
static func delete(id: String) -> bool:
	if id == open_id or not id in ids():
		return false
	SafeFileS.flush()   # nothing may still be on its way into it
	if DirAccess.rename_absolute(folder(id), folder(OLD_PREFIX + id)) != OK:
		return false
	_sweep()
	return true


# --- the phone's own settings ----------------------------------------------

static func phone_file() -> String:
	return home.path_join("phone.cfg")


## The open project's settings.cfg with the phone's own keys in place of
## whatever it says about them. Everything that reads settings.cfg uses this.
static func load_settings(cfg: ConfigFile) -> Error:
	var err := SafeFileS.load_cfg(cfg, SETTINGS)
	_take_phone_keys(cfg, ConfigFile.new())   # not the project's to say
	var mine := ConfigFile.new()
	SafeFileS.load_cfg(mine, phone_file())
	for sec in mine.get_sections():
		for key in mine.get_section_keys(sec):
			cfg.set_value(sec, key, mine.get_value(sec, key))
			err = OK
	return err


## Saves both: the phone's keys go to phone.cfg (when one changed), the rest is
## the open project's settings.cfg.
static func save_settings(cfg: ConfigFile, wait: bool = false) -> void:
	var mine := ConfigFile.new()
	SafeFileS.load_cfg(mine, phone_file())
	var was := mine.encode_to_text()
	_take_phone_keys(cfg, mine)
	if mine.encode_to_text() != was:
		SafeFileS.save_cfg(mine, phone_file())
	SafeFileS.save_cfg(cfg, SETTINGS, wait)


## Moves the phone's keys out of `cfg` into `mine`, and returns `mine`.
static func _take_phone_keys(cfg: ConfigFile, mine: ConfigFile) -> ConfigFile:
	for sec: String in PHONE:
		if not cfg.has_section(sec):
			continue
		for key: String in PHONE[sec] if not PHONE[sec].is_empty() else Array(cfg.get_section_keys(sec)):
			if cfg.has_section_key(sec, key):
				mine.set_value(sec, key, cfg.get_value(sec, key))
				cfg.erase_section_key(sec, key)
	return mine


# --- names -----------------------------------------------------------------

static func clean_name(text: String) -> String:
	var out := ""
	for c in text.replace("\t", " ").replace("\n", " "):
		if c.unicode_at(0) >= 32:
			out += c
	return " ".join(out.split(" ", false)).left(NAME_MAX).strip_edges()


## "" = `name` can be used, else why not. One project per name, whatever the
## case: the app shows names in capitals. `except` = the project being renamed.
static func name_problem(name: String, except: String = "") -> String:
	if name == "":
		return "A project needs a name."
	for p: Dictionary in list():
		if p.id != except and str(p.name).to_upper() == name.to_upper():
			return "There is already a project called %s." % name
	return ""


## `name`, or the first free "name 2", "name 3"…
static func free_name(name: String) -> String:
	var base := name
	var tail := name.get_slice(" ", name.get_slice_count(" ") - 1)
	if name.contains(" ") and tail.is_valid_int():
		base = name.trim_suffix(" " + tail)
	var out := name
	var n := 2
	while name_problem(out) != "":
		out = "%s %d" % [base.left(NAME_MAX - 4).strip_edges(), n]
		n += 1
	return out


# --- on disk ---------------------------------------------------------------

static func _use(id: String, name: String) -> void:
	open_id = id
	open_name = name
	SafeFileS.project_dir = folder(id)


static func _first() -> bool:
	var id := _create(FIRST_NAME, home)
	if id != "":
		_use(id, FIRST_NAME)
	return id != ""


## A new project with a copy of the setup files in `from`: made complete under
## a hidden name, then renamed. "" = it could not be (a full phone).
static func _create(name: String, from: String) -> String:
	var id := "p%d" % _now()
	while DirAccess.dir_exists_absolute(folder(id)):
		id += "x"
	var tmp := folder(NEW_PREFIX + id)
	var ok := DirAccess.make_dir_recursive_absolute(tmp) == OK
	for rel: String in _setup_files(from):
		ok = ok and _copy(from.path_join(rel), tmp.path_join(rel))
	var info := ConfigFile.new()
	info.set_value("project", "name", name)
	info.set_value("project", "saved", _now())
	info.set_value("project", "opened", _next_opened())
	info.save(tmp.path_join(INFO))
	var back := ConfigFile.new()
	ok = ok and back.load(tmp.path_join(INFO)) == OK and back.encode_to_text() == info.encode_to_text()
	if ok:
		SafeFileS._sync(tmp.path_join(INFO))
		SafeFileS._sync(tmp)
		ok = DirAccess.rename_absolute(tmp, folder(id)) == OK
	if not ok:
		_rmtree(tmp)
		return ""
	SafeFileS._sync(folder(""))
	return id


## The setup files in `dir`, relative to it, with their .bak (and a .tmp, which
## can be the newest: SafeFile._settle). Damaged ones that were set aside stay.
static func _setup_files(dir: String) -> PackedStringArray:
	var out: PackedStringArray = []
	for name: String in SafeFileS.SETUP:
		if name.get_extension() != "":
			for f: String in [name, name + SafeFileS.BAK, name + SafeFileS.TMP]:
				if FileAccess.file_exists(dir.path_join(f)):
					out.append(f)
			continue
		var d := DirAccess.open(dir.path_join(name))
		if d != null:
			for f in d.get_files():
				if not f.contains(".damaged-"):
					out.append(name.path_join(f))
	return out


static func _copy(src: String, dst: String) -> bool:
	DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
	if DirAccess.copy_absolute(src, dst) != OK or SafeFileS._size(dst) != SafeFileS._size(src):
		return false
	SafeFileS._sync(dst)
	return true


static func _info(id: String) -> String:
	return folder(id).path_join(INFO)


static func _set_info(id: String, values: Dictionary) -> bool:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, _info(id))   # keep what this version doesn't know
	for k: String in values:
		cfg.set_value("project", k, values[k])
	SafeFileS.save_cfg(cfg, _info(id))
	SafeFileS.flush()
	return not SafeFileS.give_up(_info(id))   # said no: it must not happen later either


static func _next_opened() -> int:
	var top := 0
	for p: Dictionary in list():
		top = maxi(top, int(p.opened))
	return top + 1


static func _now() -> int:
	return int(Time.get_unix_time_from_system())


static func _sweep() -> void:
	var d := DirAccess.open(folder(""))
	if d == null:
		return
	d.include_hidden = true
	for n in d.get_directories():
		if n.begins_with(NEW_PREFIX) or n.begins_with(OLD_PREFIX):
			_rmtree(folder(n))


static func _rmtree(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	d.include_hidden = true
	for f in d.get_files():
		d.remove(f)
	for s in d.get_directories():
		_rmtree(dir.path_join(s))
	DirAccess.remove_absolute(dir)
