extends SceneTree
## Headless check that a hidden effect (`"hidden"` in pipeline.gd's _effects: RGB
## Shift since 1.0) can't be switched on anywhere, and that saved work which has
## it on opens with the effect off, on the deck and on every mask.
##
##   godot --headless --path <project> --script tools/verify_hidden_effect.gd [-- --pro [--v1]]
##
## Run it with its own user:// (APPDATA): it writes settings and masks.

const SafeFileS := preload("res://core/safe_file.gd")
## The numbers saved work holds. They must never move.
const NUMBERS := ["Off", "RGB Shift", "Kaleidoscope", "Feedback", "Pixelate", "Chroma", "ASCII",
	"Glitch", "Bloom", "Displace", "Trails", "Slit-Scan", "Solarize"]
const HIDDEN := 1
const CHROMA := 5

var _fails := 0
var _checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	_fails += 0 if cond else 1
	print("%s  %s%s" % ["ok  " if cond else "FAIL", what, "  — " + detail if detail != "" else ""])


## Boots Main on saved work with `effect` on the deck and, on two masks, `effect` and Chroma.
func _boot(effect: int) -> Node:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	cfg.set_value("deck", "effect", effect)
	SafeFileS.save_cfg(cfg, "user://settings.cfg", true)
	var masks := ConfigFile.new()
	masks.set_value("regions", "count", 2)
	for i in 2:
		masks.set_value("region_%d" % i, "points", PackedVector2Array([Vector2(0.1, 0.1), Vector2(0.4, 0.1), Vector2(0.4, 0.4)]))
		masks.set_value("region_%d" % i, "effect", [effect, CHROMA][i])
	SafeFileS.save_cfg(masks, "user://regions.cfg", true)
	SafeFileS.flush()
	var main: Node = (load("res://scenes/Main.tscn") as PackedScene).instantiate()
	main._tour_seen = true
	root.add_child(main)
	for i in 20:
		await process_frame
	return main


func _run() -> void:
	var main := await _boot(HIDDEN)
	if not "_effects" in main:
		print("FAIL  Main did not load")
		quit(2)
		return
	var names: Array = main._effects.map(func(e: Dictionary) -> String: return str(e.name))
	_ok(names.slice(0, NUMBERS.size()) == NUMBERS, "every effect keeps its saved number", ", ".join(names))
	_ok(main._effects[HIDDEN].get("hidden", false) and main._effects[HIDDEN].shader != null, "RGB Shift is hidden, its shader is still there")

	# Saved work that has it on.
	_ok(main._effect_index == 0 and main.shader_slot.get_shader_material().shader.resource_path.ends_with("passthrough.gdshader"),
		"a project with RGB Shift on opens with the effect off", names[main._effect_index])
	var comp: Node = main._region_comp
	_ok(comp.region_count() == 2 and comp.get_effect(0) == 0 and comp._regions[0]["mesh_node"].material == null, "a mask with it on opens with the effect off")
	_ok(comp.region_count() == 2 and comp.get_effect(1) == CHROMA, "the next mask keeps Chroma")

	# The FX panel, and anything else on screen with its name.
	main._toggle_fx_panel()
	await process_frame
	_ok(not main._fx_buttons[HIDDEN].is_visible_in_tree() and main._fx_buttons[CHROMA].is_visible_in_tree(), "FX: no RGB SHIFT row, CHROMA is there")
	var seen: Array[String] = []
	for b: Button in main.find_children("*", "Button", true, false):
		if b.visible and b.text.to_upper().contains("RGB"):
			seen.append(b.text)
	_ok(seen.is_empty(), "no button on any panel names it", ", ".join(seen))
	main._fx_buttons[CHROMA].pressed.emit()
	_ok(main._effect_index == CHROMA, "a tap on CHROMA picks Chroma")
	main._set_effect(HIDDEN)
	_ok(main._effect_index == 0, "choosing it by number gives Off")

	# Stepping through the list: the desk's space bar, and a mask's FX button.
	var deck: Array[int] = []
	var mask: Array[int] = []
	main._set_effect(0)
	comp.set_effect(0, 0)
	main._region_editor._selected = 0
	for i in names.size() - 1:
		main._cycle_effect()
		deck.append(main._effect_index)
		main._region_editor._cycle_fx()
		mask.append(comp.get_effect(0))
	var want: Array[int] = []
	for i in range(2, names.size()):
		want.append(i)
	want.append(0)
	_ok(deck == want, "stepping the deck's effect skips it and comes round", str(deck))
	_ok(mask == want, "a mask's FX button skips it and comes round", str(mask))

	# OSC has no address for it; a guess changes nothing.
	main._set_effect(CHROMA)
	for a: String in ["/pvj/fx/rgb_shift", "/pvj/fx/rgb_shift/amount", "/pvj/fx"]:
		main._on_osc(a, [1])
		main._on_osc(a, ["RGB Shift"])
	_ok(main._effect_index == CHROMA, "OSC: its address is ignored")

	# The matrix moves the effect that is on; it must not bring this one in.
	for i in main.MOD_RECIPES.size():
		main._apply_mod_recipe(i)
		await process_frame
	_ok(main._effect_index == CHROMA, "MOD MATRIX: no recipe brings it in")
	print("%d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)
