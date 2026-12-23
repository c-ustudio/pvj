extends SceneTree
## Headless check of the sound at a start. PVJ plays no sound itself: "audio" is
## the microphone that drives the effects, the beat and the audio switch.
##
##   godot --headless --path <project> --script tools/verify_audio_start.gd
##
##   1. INPUT GAIN, NOISE FLOOR, ONSET SENS, AUDIO-SWITCH and ADVANCE ON start as
##      they were saved, and the mic code has them.
##   2. With the mic allowed it listens from the start. Nothing is muted but the
##      mic's own bus (or the room would come back out of the speaker).
##   3. With the mic NOT allowed (a new install; an update keeps the "no") the
##      effects still show at half strength or more, and choosing one asks for it.
##
## Run it with its own user:// (APPDATA): it writes settings.

const SafeFileS := preload("res://core/safe_file.gd")
const SAVED := {"audio_gain": 12.5, "audio_floor": 0.22, "audio_sens": 2.1, "audio_switch": true, "audio_band": 1}

var _fails := 0
var _checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _ok(cond: bool, what: String, detail: String = "") -> void:
	_checks += 1
	_fails += 0 if cond else 1
	print("%s  %s%s" % ["ok  " if cond else "FAIL", what, "  — " + detail if detail != "" else ""])


func _run() -> void:
	var cfg := ConfigFile.new()
	SafeFileS.load_cfg(cfg, "user://settings.cfg")
	for k: String in SAVED:
		cfg.set_value("deck", k, SAVED[k])
	cfg.set_value("mod", "enabled", false)
	SafeFileS.save_cfg(cfg, "user://settings.cfg", true)
	var bus: Node = root.get_node("GlobalBus")
	var main: Node = (load("res://scenes/Main.tscn") as PackedScene).instantiate()
	if not "_effects" in main:
		print("FAIL  Main did not load")
		quit(2)
		return
	main._tour_seen = true
	root.add_child(main)
	for i in 10:
		await process_frame

	_ok(is_equal_approx(bus.gain, 12.5), "INPUT GAIN starts as saved", "%.2f" % bus.gain)
	_ok(is_equal_approx(bus.beat_min_level, 0.22), "NOISE FLOOR starts as saved", "%.2f" % bus.beat_min_level)
	_ok(is_equal_approx(bus.beat_threshold, 2.1), "ONSET SENS starts as saved", "%.2f" % bus.beat_threshold)
	_ok(main._audio_switch_enabled and main._audio_band == 1, "AUDIO-SWITCH and ADVANCE ON start as saved")
	_ok(bool(ProjectSettings.get_setting("audio/driver/enable_input")), "the project has audio input on")
	_ok(bus.mic_active and bus._player.playing, "mic allowed: it listens from the start")
	var mic := AudioServer.get_bus_index("MicCapture")
	_ok(mic > 0 and AudioServer.get_bus_effect_count(mic) == 2 and AudioServer.is_bus_effect_enabled(mic, 0)
		and not AudioServer.is_bus_bypassing_effects(mic), "the mic's bus measures what it hears")
	_ok(not AudioServer.is_bus_mute(0) and is_zero_approx(AudioServer.get_bus_volume_db(0)), "the main bus is not muted, 0 dB")

	# No mic, as on a phone that was never asked.
	bus.set_process(false)
	bus._player.stop()
	bus.mic_active = false
	bus.level = 0.0
	_ok(main._deck_intensity() >= 0.5, "mic not allowed: the effects still show", "strength %.2f of 1" % main._deck_intensity())
	_ok(main._mic_label().contains("OFF"), "mic not allowed: MODE ▸ AUDIO INPUT says OFF", main._mic_label())
	main._fx_buttons[1].pressed.emit()   # a hand on FX, not OSC: only a hand can answer
	_ok(bus.mic_active, "mic not allowed: choosing an effect in FX asks for it")
	_ok("EFFECTS FOLLOW THE SOUND" in main.status.text, "…and the status line says effects follow the sound now")
	bus.mic_active = false
	main._mod_enabled = true
	main._mod_init_defaults()
	_ok(main._deck_intensity() >= 0.5, "mic not allowed, MATRIX ON with the mic on INTENSITY: the same", "%.2f" % main._deck_intensity())
	main._mod_slots[0]["src"] = main.ModSource.NONE
	_ok(is_equal_approx(main._deck_intensity(), main._mod_base), "MATRIX ON without the mic: BASE is still the hand's", "%.2f" % main._deck_intensity())
	bus.mic_active = true
	main._mod_enabled = false
	_ok(is_equal_approx(main._deck_intensity(), 0.15), "mic allowed, quiet room: 0.15 as before", "%.2f" % main._deck_intensity())
	print("%d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)
