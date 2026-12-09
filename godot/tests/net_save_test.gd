## Saved online games: host1 + join1 play and save (slot 3); host2 hosts that save with the seats swapped (a former bot becomes a
## player, a former player a bot), join2 takes the host's old faction, and join3 drops into the running game to take over a bot.
## godot --headless --path godot res://tests/net_save_test.tscn -- <role> <year>
extends Node

var role := ""
var year := 2032
var t := 0.0
var started := false
var picked := false
var done_at := -1.0
var last_holder := ""

func _ready() -> void:
	var a := OS.get_cmdline_user_args()
	role = a[0]
	year = int(a[1]) if a.size() > 1 else 2032
	Net.game_started.connect(func():
		started = true
		print(role, ": playing ", Net.me, " humans ", Game.G.world.meta.humans))
	Net.left.connect(func(_r):
		print(role, ": left")
		get_tree().quit(0))
	Net.failed.connect(func(r):
		print(role, ": FAILED ", r)
		get_tree().quit(1))
	match role:
		"host1":
			Net.host_game("Ann")
			Net.choose("na")
		"host2":
			var e: String = Net.host_saved("Ann", 3)
			print("host2: hosting save: ", e if e != "" else "ok", " seats ", Net.settings.get("saved", {}).get("seats"))
			Net.choose("eu")
		_:
			if role == "join3": await get_tree().create_timer(5.0).timeout
			Net.join_game("127.0.0.1", role)

func _process(dt: float) -> void:
	t += dt
	if t > 300.0:
		print(role, ": TIMEOUT")
		get_tree().quit(1)
	if not started:
		match role:
			"host1":
				if not picked and Net.players.size() >= 2:
					picked = true
					Net.set_bots([{"f": "eu"}, {"f": "ru"}], "std")
				if picked and Net.can_start() == "" and t > 2.0: Net.start_game()
			"host2":
				if Net.players.size() >= 2 and Net.can_start() == "" and t > 2.0: Net.start_game()
			"join1":
				if Net.players.size() >= 1 and not picked:
					picked = true
					Net.choose("jp")
			"join2":
				if Net.settings.has("saved") and not picked:
					picked = true
					Net.choose("na")
			"join3":
				if Net.settings.has("ingame") and not picked:
					picked = true
					print("join3: free seats ", Net.settings.ingame.free)
					Net.choose("ru")
		return
	var G = Game.G
	if G == null: return
	if Net.holder != last_holder:
		last_holder = Net.holder
	var stop: int = year if role in ["host1", "join1"] else year + 8
	if int(G.y) >= stop:
		if done_at < 0:
			done_at = t
			if role == "host1":
				print("host1: SAVE ", Game.save_slot(3), " at ", int(G.y), " ", G.phase, " humans ", G.world.meta.humans, " holder ", Net.holder)
		if t - done_at > 6.0: _report()
		return
	if fmod(t, 0.05) > dt: return
	if not Net.my_turn(): return
	var A = Game.AI
	A.answerAsks(G)
	if A.techStep(G):
		if Game.E.techTurn(G.world) == G.f:
			A.techTurnBot(G)
			Game.act(null)
		else: Game.next()
	else:
		A.botPhase(G)
		A.answerAsks(G)
		Game.next()

func _report() -> void:
	var G = Game.G
	var out := []
	for f in G.world.meta.order:
		var g = G.world.facs[f]
		out.append("%s:%s/%s/c%d/s%d/t%d%s" % [f, int(g.y), g.phase, int(g.cash), g.ships.size(), g.tech.size(), "/bot" if g.get("bot", false) else "/P"])
	print("RESULT ", role, " ", " ".join(out))
	get_tree().quit(0)
