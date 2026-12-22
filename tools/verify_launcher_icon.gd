extends SceneTree
## Launcher icons of the public build and the debug app that tests it, headless:
##   "$GODOT" --headless --path . --script tools/verify_launcher_icon.gd
##
## Both presets name the icon files and they have the right size, and the themed
## icon (Android 13+, the monochrome layer) is a solid, cut-out shape. Without
## that layer, or with a half see-through one, PVJ looks pale next to other apps.

const PRESETS: Array[String] = ["VJMIX Mobile", "VJMIX Mobile Debug"]
const ICONS := {
	"main_192x192": "res://branding/icon_main_192.png",
	"adaptive_foreground_432x432": "res://branding/icon_fg_432.png",
	"adaptive_background_432x432": "res://branding/icon_bg_432.png",
	"adaptive_monochrome_432x432": "res://branding/icon_mono_432.png",
}

var _checks := 0
var _failed := 0


func _init() -> void:
	var cfg := ConfigFile.new()
	_ok(cfg.load("res://export_presets.cfg") == OK, "export_presets.cfg reads")
	for preset: String in PRESETS:
		var options := ""
		for sec: String in cfg.get_sections():
			if String(cfg.get_value(sec, "name", "")) == preset:
				options = sec + ".options"
		_ok(options != "", "the preset %s exists" % preset)
		for key: String in ICONS:
			var path := String(cfg.get_value(options, "launcher_icons/" + key, ""))
			_ok(path == ICONS[key], "%s: %s is %s" % [preset, key, ICONS[key]], path)
	for key: String in ICONS:
		var img := _load(ICONS[key])
		var side := int(key.get_slice("x", key.get_slice_count("x") - 1))
		_ok(img != null and img.get_size() == Vector2i(side, side), "%s is %d x %d" % [key, side, side])
	_check_mono(_load(ICONS["adaptive_monochrome_432x432"]))
	print("%d checks, %d failed" % [_checks, _failed])
	quit(1 if _failed > 0 else 0)


func _check_mono(img: Image) -> void:
	if img == null:
		return
	var drawn := 0
	var solid := 0
	var outside := 0
	for y in img.get_height():
		for x in img.get_width():
			var a := img.get_pixel(x, y).a
			if a <= 0.03:
				continue
			drawn += 1
			if a > 0.97:
				solid += 1
			# Launchers cut the layer to a circle of 72 of its 108 dp.
			if Vector2(x + 0.5, y + 0.5).distance_to(Vector2(216, 216)) > 144.0 and a > 0.5:
				outside += 1
	_ok(drawn > 0 and drawn < 432 * 432 / 4, "the themed icon is a cut-out shape", "%d points" % drawn)
	_ok(solid > drawn * 0.75, "the themed icon is solid", "%d of %d points" % [solid, drawn])
	_ok(outside < drawn * 0.05, "the themed icon fits a round icon", "%d points outside" % outside)


func _load(path: String) -> Image:
	return Image.load_from_file(ProjectSettings.globalize_path(path))


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	if not cond:
		_failed += 1
	print("%s%s%s" % ["ok    " if cond else "FAIL: ", what, "" if detail == "" else "  — " + detail])
