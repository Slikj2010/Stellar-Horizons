## Autoload "Game": owns the rules engine, the bots and the current campaign, and tells the UI when anything changes.
## The UI never edits the game state directly: it calls the engine through act() / next() / answer() here.
extends Node

signal changed  ## the game state changed (redraw everything)
signal toast(text: String)  ## a short message for the player (an action was refused, and why)
signal campaign_started
signal sound(name: String)  ## ask the audio node to play an effect
signal rolled  ## a die roll worth showing happened (G.lastRoll): exploring, producing, harvesting, a search for life

const SAVE_PATH := "user://campaign.save"  ## the autosave (slot 0)
const SLOTS := ["user://campaign.save", "user://slot1.save", "user://slot2.save", "user://slot3.save"]
const SETTINGS_PATH := "user://settings.cfg"

## player settings, kept in user://settings.cfg. rerolls/scrapRE apply to new games, enhTrade to every game
var settings := {"rerolls": true, "scrapRE": false, "enhTrade": false, "confirmNext": true, "autosave": true, "anim": true, "sfxVol": 0.8, "musicVol": 0.45,
	"window": "windowed", "keys": {}}

## rebindable keys: [action, label, group, default key]
const KEY_ACTIONS := [
	["cam_up", "Move camera up / forward", "Camera", KEY_W], ["cam_down", "Move camera down / back", "Camera", KEY_S],
	["cam_left", "Move camera left", "Camera", KEY_A], ["cam_right", "Move camera right", "Camera", KEY_D],
	["zoom_in", "Zoom in", "Camera", KEY_E], ["zoom_out", "Zoom out", "Camera", KEY_Q],
	["rot_left", "Turn left (2.5D)", "Camera", KEY_Z], ["rot_right", "Turn right (2.5D)", "Camera", KEY_C],
	["tilt_up", "Tilt up (2.5D)", "Camera", KEY_R], ["tilt_down", "Tilt down (2.5D)", "Camera", KEY_F],
	["whole_map", "Whole map", "Camera", KEY_M], ["my_ships", "Go to my ships", "Camera", KEY_G], ["toggle_3d", "Switch flat map / 2.5D", "Camera", KEY_V],
	["next", "Next (continue the turn)", "Turn", KEY_ENTER],
	["tab_turn", "Turn screen", "Screens", KEY_F1], ["tab_sel", "Selected screen", "Screens", KEY_F2], ["tab_fac", "Faction screen", "Screens", KEY_F3],
	["tab_tech", "Technology screen", "Screens", KEY_F4], ["tab_pol", "Policy screen", "Screens", KEY_F5], ["tab_log", "Log screen", "Screens", KEY_F6],
	["go_mer", "Mercury", "Planets", KEY_1], ["go_ven", "Venus", "Planets", KEY_2], ["go_ear", "Earth", "Planets", KEY_SPACE], ["go_mar", "Mars", "Planets", KEY_3],
	["go_bel", "Asteroid Belt (press again to cycle)", "Planets", KEY_4], ["go_jup", "Jupiter", "Planets", KEY_5], ["go_sat", "Saturn", "Planets", KEY_6],
	["go_ura", "Uranus", "Planets", KEY_7], ["go_nep", "Neptune", "Planets", KEY_8], ["go_kui", "Kuiper Belt (press again to cycle)", "Planets", KEY_9],
	["go_sca", "Scattered Disc (press again to cycle)", "Planets", KEY_0], ["go_alp", "Alpha Centauri", "Planets", KEY_MINUS],
]
func key_of(action: String) -> int:
	var k = settings.keys.get(action)
	if k != null: return int(k)
	for a in KEY_ACTIONS:
		if a[0] == action: return a[3]
	return 0
## the action bound to a key, or ""
func action_of(key: int) -> String:
	for a in KEY_ACTIONS:
		if key_of(a[0]) == key: return a[0]
	return ""
## bind a key; if another action had it, that action takes this one's old key (a swap). Returns the other action, or ""
func bind_key(action: String, key: int) -> String:
	var other := action_of(key)
	var old := key_of(action)
	var ks: Dictionary = settings.keys.duplicate()
	ks[action] = key
	if other != "" and other != action: ks[other] = old
	set_setting("keys", ks)
	return other if other != action else ""
func reset_keys() -> void: set_setting("keys", {})

## Windowed, Fullscreen or Borderless windowed
func apply_window() -> void:
	if DisplayServer.get_name() == "headless": return
	match String(settings.window):
		"fullscreen":
			DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, false)
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN)
		"borderless":
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
		_:
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
			DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, false)

var data: Dictionary
var E: SHRules
var AI: SHAI
var G = null  ## the human faction's state (Dictionary), or null before a campaign starts
var pad = null  ## id of the ship staged on the faction board's launch pad
var pad_lv := {}  ## the launch vehicle paired with it on the faction board: {id: ship id, n: LV size}
var pad_msg := ""  ## why the last pairing was refused
var board_node: Node = null  ## the map board (the faction board borrows its base-counter lookup)
var sel = null  ## what is selected on the board: {t: 'ship'|'base'|'world'|'npf'|'oship', id|k}

func _ready() -> void:
	data = SHData.load_game_data()
	E = SHRules.new(data.D, data.UNITS)
	AI = SHAI.new(E)
	load_settings()
	get_tree().set_auto_accept_quit(false)
	_load_cursors()
	# buttons react to the mouse only: the keyboard is for the game's hotkeys (Space, Enter...), not for re-pressing the last button clicked
	get_tree().node_added.connect(func(n: Node): if n is BaseButton:
		n.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		n.focus_mode = Control.FOCUS_NONE)
	for act in ["ui_accept", "ui_select"]:
		for e in InputMap.action_get_events(act):
			if e is InputEventKey and (e.keycode == KEY_SPACE or e.physical_keycode == KEY_SPACE): InputMap.action_erase_event(act, e)
	apply_window.call_deferred()

# ---------------- the game's own mouse pointers ----------------
# sprite sheets of 24 frames: a swept ship pointer with a little orbiting moon (normal), the same dark with an amber edge over buttons
# and ships (hover), and a planet with two moons going round while the game loads (busy)
const CURSOR_FRAMES := 24
var _cur := {}  ## name -> Array of Images
var _cur_t := 0.0
var _cur_i := -1
var _busy := 0  ## > 0 while something is loading

func _load_cursors() -> void:
	for n in ["arrow", "hover", "busy"]:
		var img: Image = (load("res://assets/cursors/%s.png" % n) as Texture2D).get_image()
		var fr := []
		for k in CURSOR_FRAMES: fr.append(ImageTexture.create_from_image(img.get_region(Rect2i(k * 48, 0, 48, 48))))
		_cur[n] = fr
	for n in ["move", "hsize", "vsize"]: _cur[n] = [load("res://assets/cursors/%s.png" % n)]
	_set_cursors(0)
	for c in [[Input.CURSOR_MOVE, "move"], [Input.CURSOR_DRAG, "move"], [Input.CURSOR_HSIZE, "hsize"], [Input.CURSOR_VSIZE, "vsize"]]:
		Input.set_custom_mouse_cursor(_cur[c[1]][0], c[0], Vector2(3, 3))

func _set_cursors(k: int) -> void:
	Input.set_custom_mouse_cursor(_cur.arrow[k], Input.CURSOR_ARROW, Vector2(3, 3))
	Input.set_custom_mouse_cursor(_cur.hover[k], Input.CURSOR_POINTING_HAND, Vector2(3, 3))
	Input.set_custom_mouse_cursor(_cur.hover[k], Input.CURSOR_CAN_DROP, Vector2(3, 3))
	Input.set_custom_mouse_cursor(_cur.busy[k], Input.CURSOR_BUSY, Vector2(24, 24))
	Input.set_custom_mouse_cursor(_cur.busy[k], Input.CURSOR_WAIT, Vector2(24, 24))

## the loading pointer on (true) or off (false); calls nest
func set_busy(on: bool) -> void:
	_busy = maxi(0, _busy + (1 if on else -1))
	_apply_shape()

## the map pointer is over something clickable (a ship, base, world or destination)
func hover_cursor(on: bool) -> void:
	_over = on
	_apply_shape()
var _over := false
func _apply_shape() -> void:
	Input.set_default_cursor_shape(Input.CURSOR_BUSY if _busy > 0 else (Input.CURSOR_POINTING_HAND if _over else Input.CURSOR_ARROW))

func _process(dt: float) -> void:
	if _cur.is_empty() or not settings.get("anim", true): return
	_cur_t += dt
	var k := int(_cur_t * 12.0) % CURSOR_FRAMES
	if k != _cur_i:
		_cur_i = k
		_set_cursors(k)

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		autosave()
		get_tree().quit()

func quit() -> void:
	autosave()
	get_tree().quit()

# ---------------- settings ----------------
func load_settings() -> void:
	var cf := ConfigFile.new()
	if cf.load(SETTINGS_PATH) != OK: return
	for k in settings: settings[k] = cf.get_value("game", k, settings[k])
	if not (settings.keys is Dictionary): settings.keys = {}

func set_setting(k: String, v) -> void:
	settings[k] = v
	var cf := ConfigFile.new()
	for key in settings: cf.set_value("game", key, settings[key])
	cf.save(SETTINGS_PATH)
	if G != null and (k == "enhTrade" or k == "scrapRE"):
		if k == "enhTrade": apply_settings(G)
		else: G.opts.scrapRE = v
		changed.emit()

## optional rules that follow the settings in every game, saved ones included
func apply_settings(g) -> void:
	var gs: Array = g.world.facs.values() if g.world != null else [g]
	for x in gs:
		if x.get("opts") == null: x.opts = {}
		x.opts.enhTrade = settings.enhTrade

func D() -> Dictionary: return data.D
func multi() -> bool: return G != null and G.world != null

## start a campaign. opts: {scenario, variant, scrapRE, enhTrade, rerolls}; bots: [{f, variant}] (empty = solo)
func new_campaign(f: String, opts: Dictionary, bots: Array) -> void:
	set_busy(true)
	sel = null
	pad = null
	opts = opts.duplicate()
	opts.rerolls = settings.rerolls
	opts.scrapRE = settings.scrapRE
	opts.enhTrade = settings.enhTrade
	if bots.size():
		var o := opts.duplicate()
		o.human = f
		o.bots = bots
		G = E.newWorld(o)
		AI.begin(G)
	else:
		G = E.newGame(f, opts)
	campaign_started.emit()
	changed.emit()
	set_busy(false)

## run an engine call that returns null (done) or a string (why not), then refresh
func act(result) -> void:
	if Net.active and not Net.my_turn():
		_not_my_turn()
		return
	if result is String and result != "": toast.emit(result)
	_after()

func answer(choice, extra = null) -> void:
	if G == null: return
	if Net.active and not Net.my_turn():
		_not_my_turn()
		return
	G.lastRoll = null
	var r = E.answer(G, choice, extra)
	if r is String and r != "": toast.emit(r)
	_after()
	var L = G.get("lastRoll")
	if L is Dictionary and L.get("kind") == "life": rolled.emit()

## run fn (an engine call returning null or an error text) and show its roll if it made one.
## any = show any roll (exploring); otherwise only produce/harvest/life results (those with a kind)
func roll_act(fn: Callable, any := false) -> void:
	if G == null: return
	if Net.active and not Net.my_turn():
		_not_my_turn()
		return
	G.lastRoll = null
	var r = fn.call()
	act(r)
	if r is String and r != "": return
	var L = G.get("lastRoll")
	if L is Dictionary and (any or L.get("kind") != null): rolled.emit()

func next() -> void:
	if G == null or G.over: return
	if Net.active and not Net.my_turn():
		_not_my_turn()
		return
	if G.ask.size():
		toast.emit("Answer the open question first.")
		return
	sel = null
	var y0 = G.y
	set_busy(true)
	if Net.active:
		Net.hand_over(AI.advanceNet(G))
		sound.emit("next")
		_after()
		set_busy(false)
		return
	if multi(): AI.advanceWorld(G)
	else: E.advance(G)
	if G.y == y0: sound.emit("next")
	_after()
	if settings.autosave: autosave()
	set_busy(false)

func autosave() -> void:
	if G != null and not Net.active: save_slot(0)

func _not_my_turn() -> void:
	toast.emit("It is %s's turn (%s). Wait for your turn." % [Net.player_of(Net.holder) if Net.player_of(Net.holder) != "" else "a bot", Net.name_of(Net.holder)])
	Net.restore()

func _after() -> void:
	if Net.active:
		# research turns: after my choice the bots take theirs; the turn may pass to another player
		if Net.my_turn() and AI.techStep(G) and not G.ask.size():
			var h := AI.techLoopNet(G)
			if h != "" and h != G.f: Net.hand_over(h)
		Net.note_change()
		if sel != null and sel.t == "ship" and E._shipById(G, sel.id) == null: sel = null
		changed.emit()
		return
	# in a multi-faction research step, let the bots take their turns until it is the human's turn again
	if multi() and G.phase == "econ" and G.estep == "tech" and not G.ask.size(): AI.techLoop(G)
	if sel != null and sel.t == "ship" and E._shipById(G, sel.id) == null: sel = null
	changed.emit()

func select(s) -> void:
	sel = s
	changed.emit()

# ---------------- saving ----------------
func _strip(g: Dictionary) -> Dictionary:
	var o := g.duplicate()
	o.erase("world")
	o.erase("_aiGoals")
	return o

func save_game(path := SAVE_PATH) -> bool:
	if G == null: return false
	var blob: Dictionary
	if multi():
		var facs := {}
		for f in G.world.facs: facs[f] = _strip(G.world.facs[f])
		blob = {"v": 3, "meta": G.world.meta, "facs": facs}
	else:
		blob = {"v": 2, "G": _strip(G)}
	var fh := FileAccess.open(path, FileAccess.WRITE)
	if fh == null: return false
	fh.store_string(var_to_str(blob))
	return true

func has_save(path := SAVE_PATH) -> bool: return FileAccess.file_exists(path)

# ---------------- save slots: 0 is the autosave, 1-3 are manual ----------------
func slot_name(i: int) -> String: return "Autosave" if i == 0 else "Slot %d" % i
func has_slot(i: int) -> bool: return FileAccess.file_exists(SLOTS[i])
func any_slot() -> bool:
	for i in SLOTS.size():
		if has_slot(i): return true
	return false

func save_slot(i: int) -> bool:
	if not save_game(SLOTS[i]): return false
	var info := {"f": G.f, "bots": (G.world.meta.order.size() - 1) if multi() else 0,
		"seats": AI.activeFacs(G.world.meta, G.world.facs) if multi() else [G.f], "players": G.world.meta.get("humans", []).size() if multi() else 1, "y": G.y, "phase": G.phase, "over": SHRules.t(G.over), "end": G.get("endYear"),
		"at": Time.get_datetime_string_from_system(false, true)}
	var fh := FileAccess.open(SLOTS[i] + ".info", FileAccess.WRITE)
	if fh: fh.store_string(var_to_str(info))
	return true

func load_slot(i: int) -> bool: return load_game(SLOTS[i])

## every slot in one JSON file
func export_saves(path: String) -> bool:
	var saves := {}
	for i in SLOTS.size():
		if not has_slot(i): continue
		var a := FileAccess.open(SLOTS[i], FileAccess.READ)
		var b := FileAccess.open(SLOTS[i] + ".info", FileAccess.READ)
		saves[str(i)] = {"data": a.get_as_text() if a else "", "info": b.get_as_text() if b else ""}
	var fh := FileAccess.open(path, FileAccess.WRITE)
	if fh == null: return false
	fh.store_string(JSON.stringify({"app": "stellar-horizons-godot-saves", "v": 1, "exported": Time.get_datetime_string_from_system(), "saves": saves}, "\t"))
	return true

## returns a sentence for the player
func import_saves(path: String) -> String:
	var fh := FileAccess.open(path, FileAccess.READ)
	if fh == null: return "Could not read that file."
	var o = JSON.parse_string(fh.get_as_text())
	if not (o is Dictionary) or o.get("app") != "stellar-horizons-godot-saves" or not (o.get("saves") is Dictionary): return "That is not a Stellar Horizons saves file."
	var ok: Array = []
	for k in o.saves:
		var i := int(k)
		if i < 0 or i >= SLOTS.size(): continue
		var blob = str_to_var(String(o.saves[k].get("data", "")))
		if not (blob is Dictionary): continue
		var a := FileAccess.open(SLOTS[i], FileAccess.WRITE)
		if a == null: continue
		a.store_string(String(o.saves[k].data))
		a.close()
		var b := FileAccess.open(SLOTS[i] + ".info", FileAccess.WRITE)
		if b: b.store_string(String(o.saves[k].get("info", "")))
		ok.append(slot_name(i))
	return ("Imported: " + ", ".join(ok) + ". Existing saves in those slots were replaced.") if ok.size() else "No readable saves in that file."

func delete_slot(i: int) -> void:
	DirAccess.remove_absolute(SLOTS[i])
	DirAccess.remove_absolute(SLOTS[i] + ".info")

## one line about a slot: faction, bots, year and phase, when it was saved
func slot_info(i: int) -> String:
	if not has_slot(i): return "Empty"
	var fh := FileAccess.open(SLOTS[i] + ".info", FileAccess.READ)
	var o = str_to_var(fh.get_as_text()) if fh else null
	if not (o is Dictionary): return "Saved campaign"
	var D: Dictionary = data.D
	var txt: String = D.FAC[o.f].n if D.FAC.has(o.f) else str(o.f)
	if int(o.get("players", 1)) > 1: txt = "Online game, %d players · you were %s · %d factions" % [int(o.players), txt, int(o.bots) + 1]
	elif int(o.bots): txt += " + %d bot%s" % [o.bots, "s" if int(o.bots) > 1 else ""]
	txt += " · " + (("finished %s" % str(o.end)) if o.over else "%d · %s" % [int(o.y), E.PHASE_NAME.get(o.phase, o.phase)])
	return txt + " · " + str(o.at)

func load_game(path := SAVE_PATH) -> bool:
	var fh := FileAccess.open(path, FileAccess.READ)
	if fh == null: return false
	var blob = str_to_var(fh.get_as_text())
	if not (blob is Dictionary): return false
	sel = null
	pad = null
	if blob.get("v") == 3:
		for f in blob.facs: blob.facs[f].world = null
		if blob.meta.has("humans"): AI.setSeats(blob.meta, blob.facs, [], String(blob.meta.human), false)
		G = E.attachWorld(blob.facs, blob.meta)
	elif blob.get("v") == 2:
		G = blob.G
		G.world = null
	else: return false
	apply_settings(G)
	campaign_started.emit()
	changed.emit()
	return true

# ---------------- online games ----------------
## start the world for an online game. The host's faction is `f`; opts.humans lists the other players
func new_net_campaign(f: String, opts: Dictionary, bots: Array) -> void:
	sel = null
	pad = null
	opts = opts.duplicate()
	opts.rerolls = settings.rerolls
	opts.scrapRE = settings.scrapRE
	opts.enhTrade = settings.enhTrade
	var o := opts.duplicate()
	o.human = f
	o.bots = bots
	G = E.newWorld(o)
	campaign_started.emit()
	changed.emit()

## a save slot's contents (null if empty or unreadable)
func read_slot(i: int):
	var fh := FileAccess.open(SLOTS[i], FileAccess.READ)
	if fh == null: return null
	var blob = str_to_var(fh.get_as_text())
	return blob if blob is Dictionary else null

## start an online game from a saved campaign: `humans` take their seats, the rest of the active factions are bots
func net_from_save(blob: Dictionary, humans: Array, me: String) -> void:
	sel = null
	pad = null
	for f in blob.facs: blob.facs[f].world = null
	AI.setSeats(blob.meta, blob.facs, humans, me, true)
	G = E.attachWorld(blob.facs, blob.meta)
	apply_settings(G)
	campaign_started.emit()
	changed.emit()

## seats changed during an online game: apply to my copy of the world without touching anything else
func net_seats(humans: Array) -> void:
	if G == null or G.world == null: return
	AI.setSeats(G.world.meta, G.world.facs, humans, G.f, true)
	changed.emit()

## the whole world as one blob (shared tables stored once)
func pack_world(holder: String, seq: int) -> PackedByteArray:
	var facs := {}
	for f in G.world.facs:
		var g := _strip(G.world.facs[f])
		g.erase("w")
		g.erase("fly")
		facs[f] = g
	var blob := {"meta": G.world.meta, "facs": facs, "w": G.w, "fly": G.fly, "holder": holder, "seq": seq}
	var raw := var_to_bytes(blob)
	var out := PackedByteArray()
	out.resize(4)
	out.encode_u32(0, raw.size())
	out.append_array(raw.compress(FileAccess.COMPRESSION_ZSTD))
	return out

func unpack_world(bytes: PackedByteArray) -> Dictionary:
	var size := bytes.decode_u32(0)
	return bytes_to_var(bytes.slice(4).decompress(size, FileAccess.COMPRESSION_ZSTD))

## use a received snapshot as my game. first = the game just started (build the screens)
func net_apply(blob: Dictionary, me: String, first: bool) -> void:
	var facs: Dictionary = blob.facs
	for f in facs:
		facs[f].w = blob.w
		facs[f].fly = blob.fly
	var meta: Dictionary = blob.meta
	meta.human = me
	var world := {"meta": meta, "facs": facs}
	for f in facs: facs[f].world = world
	G = facs[me]
	apply_settings(G)
	if first:
		sel = null
		pad = null
		campaign_started.emit()
	changed.emit()

## the world changed outside the normal flow (a snapshot arrived, the host started): redraw
func net_changed() -> void:
	changed.emit()
