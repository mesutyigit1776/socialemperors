extends SceneTree
## A long automated run that plays the village the way a player does, without a
## window, and looks for script errors, save damage and broken rules.
##
##   godot --headless --path godot --script res://checks/long_run.gd -- --data <data folder>
##       [--seed N] [--actions N | --minutes N] [--save <file>] [--out <folder>] [--every K] [--no-boost]
##
## The run starts from a new empire (villages/initial.json of the data folder)
## or from --save, always on a copy in --out. A simulated clock moves forward
## between the actions, from seconds to days, so that production, training,
## timers, shields, the shop rotation and the login bonus advance. Each step
## draws an action from a weighted list with a random generator that --seed
## sets, and runs it with the same domain code that the screens use (Village,
## the battles, the neighbour source). An action that is not possible in the
## current state is skipped and counted.
##
## After each action the run saves the village with the real save code, as the
## game does, and checks the invariants of the save. Every K actions (25) it
## also loads the file again with Village.load_from_file() and compares the
## loaded state with the state before the save, and it checks the .bak file.
## An engine or script error (it listens with a Logger) is a fault too. A fault
## prints the seed, the action number and the arguments, and keeps the last good
## save and the bad save in --out. The exit code is the number of faults.
##
## Unlike the checks, it does not compare numbers with the original game: it
## looks for states that no rule of the game allows. By default it gives the
## player gold, wood, stone, food and cash when they run low (--no-boost
## turns this off), so that the run can reach high levels and the rules of
## all buildings. The mini-game of the Rider Academy is not played: the actions
## that it guards run as a won game. The tutorial is skipped.

const NEIGHBOUR_FOLDERS := ["static", "friend", "mock", "enemy"]
const BASE_TIME := 1790000000
const FPS := 30
const ORDER_INTERVAL := 90  ## Frames between the orders of the player in a battle.
const QUEST_FRAMES := 30 * 60 * 12
const PVP_EXTRA_FRAMES := 30 * 30
const SURVIVAL_FRAMES := 30 * 60 * 6
const TOURNAMENT_FRAMES := 30 * 60 * 5
const FIGHT_FRAMES := 30 * 60 * 3
const STORE_CATEGORIES: Array[int] = [1, 2, 3, 4, 5, 12]
## Buildings with rules of their own. The run builds them more often than a random choice would.
const SPECIAL_BUILDINGS: Array[int] = [23, 188, 189, 335, 345, 346, 1233, 1255, 486, 239, 1345, 1346, 1529, 1463, 373, 1394, 225, 227, 1284, 234, 361, 266, 352, 387, 389, 218, 226, 416, 224, 299, 221]
const RESOURCES: Array[String] = ["g", "w", "s", "f", "c", "m", "p"]
const BOOST := {"g": 200000, "w": 100000, "s": 100000, "f": 100000, "c": 60, "m": 30, "p": 500}
## Action kind -> weight. The battles are rare because they take the most time.
const WEIGHTS := {
	"buy_item": 14, "collect": 12, "start_work": 4, "hurry": 1, "train": 9, "speed_up": 1, "unqueue": 1,
	"sell": 3, "move": 4, "rotate": 2, "store_item": 2, "place_stored": 3, "buy_land": 1,
	"unit_walk": 3, "unit_enter": 5, "unit_harvest": 4, "capture": 2, "mount": 1, "pop_unit": 3, "warehouse": 1, "sacrifice": 1,
	"special_building": 14, "collections": 2, "packs": 2, "market": 2,
	"quest": 3, "pvp": 2, "survival": 1.5, "tournament": 1,
	"spell_shop": 2, "visit_neighbour": 2, "server_assist": 1, "accept_assist": 1, "being_attacked": 1, "shield": 1,
	"town_quest": 2, "rename": 0.5, "travel": 0.7, "second_town": 1.5, "offers": 1, "unit_collection": 1,
	"daily_bonus": 0.5, "reload": 0.7, "bad_input": 1.5, "forge": 2,
}

## Catches the errors and warnings that the engine and the scripts report.
class ErrorCatcher extends Logger:
	var errors: Array[String] = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING:
			return
		if rationale.contains("resources still in use at exit") or code.contains("resources still in use at exit"):
			return
		var text := "%s (%s:%d %s)" % [rationale if not rationale.is_empty() else code, file.get_file(), line, function]
		for backtrace in script_backtraces:
			text += "\n" + backtrace.format(0, 4)
		errors.append(text)


var _config: GameConfig
var _store: Store
var _data := ""
var _out := ""
var _seed := 1
var _max_actions := -1
var _deadline_msec := -1
var _every := 25
var _boost := true
var _rng := RandomNumberGenerator.new()
var _catcher := ErrorCatcher.new()
var _village: Village
var _path := ""
var _goal_steps := {}
var _goals: GoalBook
var _specials: SpecialActions
var _town_quests: TownQuests
var _unit_collections: UnitCollections
var _forge: IslandForge  ## The Island Forge, an event that runs for the whole run.
var _neighbours: NeighbourSource
var _spell_graphics: Dictionary
var _groups: Array[VillageAttacks.Group] = []
var _now := BASE_TIME
var _town := 0
var _known_level := 0
var _store_key := []
var _last_day := -1
var _action_no := 0
var _kind := ""
var _args := ""
var _done := {}
var _skipped := {}
var _faults: Array[String] = []
var _reported := {}
var _baseline := {}
var _last_saved_text := ""
var _saved_once := false
var _log: FileAccess
var _won_quests := 0
var _lost_quests := 0
var _pvp_won := 0
var _pvp_lost := 0
var _survival_played := 0
var _tournament_played := 0
var _tournament_won := 0
var _fights := 0
var _calm_positions := 0
var _battle_frames := 0
var _visited := {}
var _stats := {}
var _unit_total := 0


func _init() -> void:
	OS.add_logger(_catcher)
	var args := OS.get_cmdline_user_args()
	if not _parse(args):
		quit(1)
		return
	_config = GameConfig.load_from_file(_data.path_join("config.json"))
	_store = Store.load_from_file(_data.path_join("shop.json"), _config) if _config != null else null
	var graphics: Variant = BattleSpell.read_graphics(_data.path_join("spells.json")) if _config != null else null
	if _store == null or graphics == null:
		push_error("Cannot read the imported data in '%s'." % _data)
		quit(1)
		return
	_spell_graphics = graphics
	_rng.seed = _seed
	if not _prepare():
		quit(1)
		return
	var started := Time.get_ticks_msec()
	while _action_no < _max_actions or (_max_actions < 0 and Time.get_ticks_msec() < _deadline_msec):
		_step()
	_summary(Time.get_ticks_msec() - started)
	OS.remove_logger(_catcher)
	_log.close()
	quit(_faults.size())


func _parse(args: PackedStringArray) -> bool:
	var i := 0
	var timed := false
	while i < args.size():
		match args[i]:
			"--data":
				_data = args[i + 1]
				i += 2
			"--seed":
				_seed = int(args[i + 1])
				i += 2
			"--actions":
				_max_actions = int(args[i + 1])
				i += 2
			"--minutes":
				_deadline_msec = Time.get_ticks_msec() + int(float(args[i + 1]) * 60000)
				timed = true
				i += 2
			"--save":
				_path = args[i + 1]
				i += 2
			"--out":
				_out = args[i + 1]
				i += 2
			"--every":
				_every = maxi(int(args[i + 1]), 1)
				i += 2
			"--no-boost":
				_boost = false
				i += 1
			_:
				push_error("Unknown option '%s'." % args[i])
				return false
	if _data.is_empty():
		push_error("Give the data folder: -- --data <folder>")
		return false
	if not timed and _max_actions < 0:
		_max_actions = 500
	if timed:
		_max_actions = -1
	if _out.is_empty():
		_out = ProjectSettings.globalize_path("user://long_run/seed_%d" % _seed)
	return true


## Copies the neighbour villages and the start save to the output folder and loads the village.
func _prepare() -> bool:
	DirAccess.make_dir_recursive_absolute(_out)
	_log = FileAccess.open(_out.path_join("actions.log"), FileAccess.WRITE)
	for folder: String in NEIGHBOUR_FOLDERS:
		var from := _data.path_join("neighbours").path_join(folder)
		var to := _out.path_join("neighbours").path_join(folder)
		DirAccess.make_dir_recursive_absolute(to)
		if DirAccess.dir_exists_absolute(from):
			for file in DirAccess.get_files_at(from):
				DirAccess.copy_absolute(from.path_join(file), to.path_join(file))
	_neighbours = NeighbourSource.load_from(_out.path_join("neighbours"), _config)
	var work := ""
	if _path.is_empty():
		work = Village.new_empire(_data.path_join("villages/initial.json"), _out, "LongRun", _config, _now)
	else:
		work = _out.path_join("work.save.json")
		if DirAccess.copy_absolute(_path, work) != OK:
			push_error("Cannot copy the save '%s'." % _path)
			return false
	if work.is_empty():
		return false
	_path = work
	var village := Village.load_from_file(_path, _config)
	if village == null:
		return false
	if village.tutorial_step() == 0 and village.is_first_map():
		village.set_tutorial_step(Tutorial.LAST_STEP)
		village.add_tutorial_nest(_now)
	_attach(village)
	for text: String in _violations():
		_baseline[_generic(text)] = true
		print("NOTE start save: %s" % text)
	_save()
	_copy_good()
	print("long_run seed=%d data=%s out=%s start level=%d items=%d" % [_seed, _data, _out, _village.get_level(), _village.items.size()])
	return true


## Binds the helper objects to a village, as the start of the game does.
func _attach(village: Village) -> void:
	_village = village
	_village.neighbour_ids.assign(_neighbours.neighbours(village.player_id()).map(func(entry: Dictionary) -> String: return entry["pid"]))
	_goals = GoalBook.new(village, _config, _goal_steps)
	_specials = SpecialActions.new(village, _config, _rng)
	_town_quests = TownQuests.new(village, _config, _rng)
	_unit_collections = UnitCollections.new(_config, village)
	_forge = IslandForge.new(_config.collect_game, village, BASE_TIME - 1, BASE_TIME + 3650 * 86400) if not _config.collect_game.is_empty() else null
	village.happened.connect(func(kind: VillageEvent.Kind, data: Dictionary) -> void:
		if kind == VillageEvent.Kind.UNIT_ARRIVED:
			village.achieve_unit(data["unit"])
			_unit_collections.add_unit(data["unit"]))
	for placed in village.items:
		if village.is_own_unit(placed):
			village.achieve_unit(placed.item_id)
	_store_key = []
	_known_level = village.get_level()
	_last_day = _now / 86400
	_init_map()


## What the client does when it loads a map, see main.gd _init_map().
func _init_map() -> void:
	_village.remove_summoned()
	_known_level = _village.get_level()
	_goals.on_map_loaded()
	_village.clean_border(_rng)
	var attacks := VillageAttacks.new(_village, _config, _rng)
	attacks.spawn_idle_enemies(_now)
	_groups = attacks.attacks()
	_village.spawn_resources(_now, _rng)
	_village.spawn_animals(_now, _rng)
	_update_store()
	if _village.get_level() >= Village.PUBLISH_SCORE_LEVEL:
		_village.publish_score(_village.client_xp())
	var shown := _village.start_daily_bonus(_now)
	if shown.get("shown", false):
		_take_daily_bonus_unit()
	_save()


## The unit of the login bonus goes to the item store, as the window of the login bonus does.
func _take_daily_bonus_unit() -> void:
	var state: Dictionary = _village._document["privateState"]
	var day := int(state.get("lastDayRewarded", 0))
	if day >= 1 and day <= _config.daily_bonus.size():
		var reward: Dictionary = _config.daily_bonus[day - 1]["reward"]
		if reward.has("u") and state.get("_ls_unit_day") != day:
			state["_ls_unit_day"] = day
			_village.add_daily_bonus_unit(int(reward["u"]))


## The free buildings of a new level and of a new rotation period, see main.gd _update_store().
func _update_store() -> void:
	var key := [_village.get_level(), _store.rotation_end(_now)]
	if key != _store_key:
		_store_key = key
		_village.add_free_buildings(_now)


# ---------------------------------------------------------------------------
# The loop
# ---------------------------------------------------------------------------

func _step() -> void:
	_action_no += 1
	_advance_time()
	if _boost:
		_top_up()
	var kind := _pick_kind()
	_kind = kind
	_args = ""
	var before := _village.get_level()
	var result := _run(kind)
	var table := _done if result else _skipped
	table[kind] = int(table.get(kind, 0)) + 1
	_log.store_line("%d %s t=%d lvl=%d %s%s" % [_action_no, kind, _now - BASE_TIME, _village.get_level(), _args, "" if result else " (skipped)"])
	_log.flush()
	if _fight_due() and _village.get_level() >= 1:
		_kind = "village_fight"
		_args = ""
		if _village_fight():
			_done["village_fight"] = int(_done.get("village_fight", 0)) + 1
	_housekeeping()
	_collect_errors()
	_check_state()
	if _action_no % _every == 0:
		_check_round_trip()
	if _village.get_level() > before and _village.get_level() % 10 == 0:
		print("seed=%d action=%d level %d" % [_seed, _action_no, _village.get_level()])


func _pick_kind() -> String:
	var total := 0.0
	for kind: String in WEIGHTS:
		total += float(WEIGHTS[kind])
	var roll := _rng.randf() * total
	for kind: String in WEIGHTS:
		roll -= float(WEIGHTS[kind])
		if roll <= 0.0:
			return kind
	return "collect"


func _run(kind: String) -> bool:
	match kind:
		"buy_item": return _buy_item()
		"collect": return _collect(false)
		"hurry": return _collect(true)
		"start_work": return _start_work()
		"train": return _train()
		"speed_up": return _speed_up()
		"unqueue": return _unqueue()
		"sell": return _sell()
		"move": return _move()
		"rotate": return _rotate()
		"store_item": return _store_item()
		"place_stored": return _place_stored()
		"buy_land": return _buy_land()
		"unit_walk": return _unit_walk()
		"unit_enter": return _unit_enter()
		"unit_harvest": return _unit_harvest()
		"capture": return _capture()
		"mount": return _mount()
		"pop_unit": return _pop_unit()
		"warehouse": return _warehouse()
		"sacrifice": return _sacrifice()
		"special_building": return _special_building()
		"collections": return _panel_action(SpecialActions.View.COLLECTIONS)
		"packs": return _panel_action(SpecialActions.View.PACKS)
		"market": return _market()
		"quest": return _quest()
		"pvp": return _pvp()
		"survival": return _survival()
		"tournament": return _tournament()
		"spell_shop": return _spell_shop()
		"visit_neighbour": return _visit_neighbour()
		"server_assist": return _server_assist()
		"accept_assist": return _accept_assist()
		"being_attacked": return _being_attacked()
		"shield": return _shield()
		"town_quest": return _town_quest()
		"rename": return _rename()
		"travel": return _travel()
		"second_town": return _second_town()
		"offers": return _offers()
		"unit_collection": return _unit_collection()
		"daily_bonus": return _daily_bonus()
		"reload": return _reload()
		"bad_input": return _bad_input()
		"forge": return _forge_action()
	push_error("Unknown action kind %s." % kind)
	return false


## The time between two actions: mostly seconds, sometimes hours or days.
func _advance_time() -> void:
	var roll := _rng.randf()
	var seconds := 0
	if roll < 0.62:
		seconds = _rng.randi_range(1, 60)
	elif roll < 0.88:
		seconds = _rng.randi_range(60, 1800)
	elif roll < 0.97:
		seconds = _rng.randi_range(1800, 6 * 3600)
	else:
		seconds = _rng.randi_range(6 * 3600, 3 * 86400)
	_now += seconds
	for group in _groups:
		group.frames += seconds * FPS
	if _now / 86400 != _last_day:
		_last_day = _now / 86400
		_daily_bonus()


## The tick of main.gd _on_clock(): trained units come out, sacrifices end, deposits grow.
func _housekeeping() -> void:
	for placed in _village.items.duplicate():
		var unit := _village.complete_training(placed, _now)
		while unit != null:
			unit = _village.complete_training(placed, _now)
		_village.complete_sacrifice(placed, _now)
	_village.regrow(_now, _rng)
	if _town_quests.start(_now):
		pass
	else:
		_town_quests.update(_now)
	_update_store()
	while _known_level < _village.get_level():
		_known_level += 1
		var attacks := VillageAttacks.new(_village, _config, _rng, _groups)
		_groups.append_array(attacks.attacks())
		attacks.orc_dragon(_known_level, _now)
	_save()


## Gives the player resources when they run low, so that a long run does not stop at a lack of gold.
func _top_up() -> void:
	for code: String in BOOST:
		var low: int = BOOST[code] / 4
		if _village.get_resource(code) < low and _rng.randf() < 0.3:
			_village._add_resource(code, BOOST[code])
			_stats["boosts"] = int(_stats.get("boosts", 0)) + 1


func _save() -> bool:
	var error := _village.save_to_file(_path)
	if error != OK:
		_fault("the save failed: %s" % error_string(error))
		return false
	_saved_once = true
	return true


# ---------------------------------------------------------------------------
# Faults
# ---------------------------------------------------------------------------

func _fault(text: String, once_key := "") -> void:
	var key := once_key if not once_key.is_empty() else text
	if _reported.has(key):
		return
	_reported[key] = true
	var message := "FAULT seed=%d action=%d kind=%s args=[%s]: %s" % [_seed, _action_no, _kind, _args, text]
	print(message)
	_faults.append(message)
	var bad := _out.path_join("bad_%d.save.json" % _action_no)
	_village.save_to_file(bad)
	DirAccess.remove_absolute(bad + ".bak")
	_log.store_line("FAULT " + message)
	_log.flush()


func _collect_errors() -> void:
	if _catcher.errors.is_empty():
		return
	var errors := _catcher.errors.duplicate()
	_catcher.errors.clear()
	for text in errors:
		_fault("engine or script error: %s" % text, "error:" + text.get_slice("\n", 0))


func _copy_good() -> void:
	DirAccess.copy_absolute(_path, _out.path_join("last_good.save.json"))


# ---------------------------------------------------------------------------
# Invariants and the round trip of the save
# ---------------------------------------------------------------------------

func _canonical(value: Variant) -> String:
	return JSON.stringify(VillageMap._whole_numbers_as_int(value), "", true)


## The broken rules of the village now, as a dictionary of text -> true.
func _violations() -> Dictionary:
	var found := {}
	var doc: Dictionary = _village._document
	for code in RESOURCES:
		if _village.get_resource(code) < 0:
			found["%s is negative: %d" % [code, _village.get_resource(code)]] = true
	# The client does not check the level when it loads a save, so a level below its experience is allowed
	# (see VillageMap._add_xp()). A level above what the experience of the client reaches is not: the server
	# adds the experience of free items without a new level, and the client does not count it (client_xp()).
	var level := _village.get_level()
	var expected := 1
	while expected < _config.levels.size() and _village.client_xp() >= _config.levels[expected].exp_required:
		expected += 1
	if level > expected:
		found["level %d is above what %d XP of the client reaches (level %d); the save has %d XP, %d of it free items not counted by the client" % [level, _village.client_xp(), expected, _village.get_xp(), _village.get_xp() - _village.client_xp()]] = true
	var entries: Array = _village._map["items"]
	var saved_count := _village.items.filter(func(placed: Village.PlacedItem) -> bool: return not _village.is_unsaved(placed)).size()
	if entries.size() != saved_count:
		found["the map has %d item entries but the village has %d items" % [entries.size(), saved_count]] = true
	var cover := {}
	var counts := {}
	var houses := 0
	var towers := 0
	var hall := -1
	for placed in _village.items:
		var item := _config.get_item(placed.item_id)
		if item == null:
			found["item %d is not in the configuration" % placed.item_id] = true
			continue
		var area := VillageMap.footprint(item, placed.tile)
		if not Rect2i(0, 0, IsoGrid.MAP_TILES, IsoGrid.MAP_TILES).encloses(area):
			found["%s at %s is outside the map" % [item.name, placed.tile]] = true
			continue
		# A unit keeps its walking direction (0 to 7) in the frame; a building its turn.
		if placed.frame < 0 or (placed.frame >= maxi(item.max_frame, 1) and not item.is_unit()):
			found["%s at %s has the direction %d of %d" % [item.name, placed.tile, placed.frame, item.max_frame]] = true
		if _village.can_move(placed):
			for y in range(area.position.y, area.end.y):
				for x in range(area.position.x, area.end.x):
					if not IsoGrid.land_area_number(Vector2i(x, y) / IsoGrid.LAND_TILES) in _village.owned_land:
						found["%s at %s is on land that the player does not own" % [item.name, placed.tile]] = true
		if _village.is_unsaved(placed):
			continue
		counts[item.id] = int(counts.get(item.id, 0)) + 1
		for inside_id in _village.units_in(placed):
			counts[inside_id] = int(counts.get(inside_id, 0)) + 1
		if item.subcat_functional == ConstructionLimits.SUBCAT_HOUSE and item.id != ConstructionLimits.BATHS and _village.can_move(placed):
			houses += 1
		if item.subcat_functional == ConstructionLimits.SUBCAT_TOWER and _village.can_move(placed):
			towers += 1
		if item.subcat_functional == ConstructionLimits.SUBCAT_TOWNHALL:
			hall = item.id
		var inside := _village.units_in(placed)
		if inside.size() > maxi(item.unit_capacity, 0) and not item.is_unit():
			found["%s at %s has %d units inside, room for %d" % [item.name, placed.tile, inside.size(), item.unit_capacity]] = true
		for y in range(area.position.y, area.end.y):
			for x in range(area.position.x, area.end.x):
				var tile := Vector2i(x, y)
				var key := tile
				if not cover.has(key):
					cover[key] = []
				cover[key].append(placed)
	for tile: Vector2i in cover:
		var here: Array = cover[tile]
		if here.size() < 2:
			continue
		var buildings := here.filter(func(placed: Village.PlacedItem) -> bool: return not _config.get_item(placed.item_id).is_unit())
		var farms := buildings.filter(func(placed: Village.PlacedItem) -> bool: return _config.get_item(placed.item_id).subcat_functional == VillageUnits.SUBCAT_FARM)
		var units := here.size() - buildings.size()
		var names := here.map(func(placed: Village.PlacedItem) -> String: return "%s" % _config.get_item(placed.item_id).name)
		if buildings.size() > 1:
			found["buildings overlap at %s: %s" % [tile, names]] = true
		elif units > 0 and not buildings.is_empty() and farms.is_empty() and not _village.quest_roles.has(buildings[0]):
			found["a unit stands on a building at %s: %s" % [tile, names]] = true
		elif units > 1 and buildings.is_empty():
			found["units stand on one tile at %s: %s" % [tile, names]] = true
	for id: int in counts:
		var limited := _config.get_item(id)
		if limited != null and limited.is_unit() and limited.units_limit > 0 and counts[id] > limited.units_limit and (limited.race == _village.race or limited.race == VillageUnits.RACE_ALL):
			found["the map has %d of the unit %s, the limit is %d" % [counts[id], limited.name, limited.units_limit]] = true
		if ConstructionLimits.MAX_PER_ITEM.has(id) and counts[id] > ConstructionLimits.MAX_PER_ITEM[id] and _village.race == "h":
			found["the map has %d of item %d, the limit is %d" % [counts[id], id, ConstructionLimits.MAX_PER_ITEM[id]]] = true
	if houses > _config.townhall_house_limit.get(hall, 0) and hall >= 0 and _village.race == "h":
		found["the map has %d houses, the town hall %d allows %d" % [houses, hall, _config.townhall_house_limit.get(hall, 0)]] = true
	if towers > _village.owned_land.size() * ConstructionLimits.MAX_TOWERS_PER_LAND_AREA:
		found["the map has %d towers on %d land areas" % [towers, _village.owned_land.size()]] = true
	var private: Dictionary = doc["privateState"]
	for key: String in ["completedMissions", "rewardedMissions", "collectionsCompleted"]:
		var list: Variant = private.get(key)
		if list is Array:
			var seen := {}
			for value: Variant in list:
				if seen.has(value):
					found["%s has %s twice" % [key, value]] = true
				seen[value] = true
	for entry: Variant in entries:
		if not (entry is Array and entry.size() >= 8):
			found["an item entry has the wrong form: %s" % str(entry).left(80)] = true
			continue
		for index in 5:
			if not (entry[index] is int or entry[index] is float) or is_nan(float(entry[index])):
				found["an item entry has a wrong number at %d: %s" % [index, str(entry).left(80)]] = true
	_scan_numbers(doc, "", found, 0)
	if _village.population() < 0:
		found["the population is negative"] = true
	return found


## Finds numbers that are not finite, and negative counts of the lists that the server reads as counts.
func _scan_numbers(value: Variant, path: String, found: Dictionary, depth: int) -> void:
	if depth > 12:
		return
	if value is float and (is_nan(value) or is_inf(value)):
		found["%s is not a finite number" % path] = true
	elif value is Array:
		for i in value.size():
			_scan_numbers(value[i], "%s[%d]" % [path, i], found, depth + 1)
	elif value is Dictionary:
		for key: Variant in value:
			_scan_numbers(value[key], "%s/%s" % [path, key], found, depth + 1)


func _check_state() -> void:
	var found := _violations()
	for text: String in found:
		if _baseline.has(_generic(text)):
			continue
		_fault("broken rule: %s" % text, "rule:" + _generic(text))


## A message without its numbers, so that the same broken rule is reported once.
func _generic(text: String) -> String:
	return RegEx.create_from_string("[-0-9(),. ]+").sub(text, "#", true)


## Saves, loads the file again and compares. Also checks the .bak file.
func _check_round_trip() -> void:
	var before := _canonical(_village._document)
	var items_before := _item_list(_village)
	if not _save():
		return
	var text := FileAccess.get_file_as_string(_path)
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary:
		_fault("the saved file is not valid JSON or not an object")
		return
	if _canonical(parsed) != before:
		_fault("the saved file differs from the village document: %s" % _first_difference(before, _canonical(parsed)), "roundtrip-file")
	var loaded := Village.load_from_file(_path, _config, _town)
	if loaded == null:
		_fault("the saved file cannot be loaded again")
		return
	if _canonical(loaded._document) != before:
		_fault("the loaded village differs from the saved one: %s" % _first_difference(before, _canonical(loaded._document)), "roundtrip-load")
	if _item_list(loaded) != items_before:
		_fault("the loaded village has other items than the saved one", "roundtrip-items")
	for code in RESOURCES:
		if loaded.get_resource(code) != _village.get_resource(code):
			_fault("the loaded village has %d %s, the saved one %d" % [loaded.get_resource(code), code, _village.get_resource(code)], "roundtrip-resource")
	if loaded.get_level() != _village.get_level() or loaded.owned_land != _village.owned_land or loaded.stored_items() != _village.stored_items():
		_fault("the loaded village has another level, land or item store", "roundtrip-state")
	if _saved_once and not _last_saved_text.is_empty():
		var backup := FileAccess.get_file_as_string(_path + ".bak")
		if backup != _last_saved_text and backup != text:
			_fault("the .bak file is neither the previous save nor the current one", "bak")
		elif JSON.parse_string(backup) == null:
			_fault("the .bak file is not valid JSON", "bak-json")
	_last_saved_text = text
	if _faults.is_empty():
		_copy_good()


func _item_list(village: Village) -> Array:
	var list := []
	for placed in village.items:
		if not village.is_unsaved(placed):
			list.append([placed.item_id, placed.tile.x, placed.tile.y, placed.frame])
	return list


func _first_difference(a: String, b: String) -> String:
	var limit := mini(a.length(), b.length())
	for i in limit:
		if a[i] != b[i]:
			return "at character %d: '%s' against '%s'" % [i, a.substr(maxi(i - 40, 0), 90), b.substr(maxi(i - 40, 0), 90)]
	return "lengths %d and %d" % [a.length(), b.length()]


## The state of the save as text, to check that a refused action changes nothing.
func _snapshot() -> int:
	return _canonical(_village._document).hash()


## A refused action must leave the save as it was.
func _expect_unchanged(snapshot: int, what: String) -> void:
	if _snapshot() != snapshot:
		_fault("a refused action changed the save: %s" % what, "refused:" + what.get_slice(" ", 0) + _kind)


# ---------------------------------------------------------------------------
# Helpers for the actions
# ---------------------------------------------------------------------------

func _pick(list: Array) -> Variant:
	return list[_rng.randi_range(0, list.size() - 1)] if not list.is_empty() else null


func _item_def(placed: Village.PlacedItem) -> GameConfig.ItemDef:
	return _config.get_item(placed.item_id)


func _own_units() -> Array[Village.PlacedItem]:
	var result: Array[Village.PlacedItem] = []
	for placed in _village.items:
		if _village.is_own_unit(placed) and not _village.is_summoned(placed):
			result.append(placed)
	return result


func _buildings(filter: Callable) -> Array[Village.PlacedItem]:
	var result: Array[Village.PlacedItem] = []
	for placed in _village.items:
		var item := _item_def(placed)
		if item != null and not item.is_unit() and filter.call(placed):
			result.append(placed)
	return result


func _random_tile() -> Vector2i:
	if _village.owned_land.is_empty():
		return Vector2i(_rng.randi_range(0, 99), _rng.randi_range(0, 99))
	var area: int = _pick(Array(_village.owned_land))
	return Vector2i(((area - 1) % IsoGrid.LAND_AREAS) * IsoGrid.LAND_TILES + _rng.randi_range(0, IsoGrid.LAND_TILES - 1), ((area - 1) / IsoGrid.LAND_AREAS) * IsoGrid.LAND_TILES + _rng.randi_range(0, IsoGrid.LAND_TILES - 1))


## A tile where the item can stand, or ANY_TILE after some tries.
func _free_tile_for(item: GameConfig.ItemDef, ignored: Village.PlacedItem = null) -> Vector2i:
	for i in 60:
		var tile := _random_tile()
		if _village.check_location(item, tile, ignored) == Village.Placement.OK:
			return tile
	return Village.ANY_TILE


## Counts why a battle action was skipped; returns false.
func _skip(reason: String) -> bool:
	_stats["skip " + reason] = int(_stats.get("skip " + reason, 0)) + 1
	return false


func _note(text: String) -> void:
	_args += (" " if not _args.is_empty() else "") + text


func _affordable(item: GameConfig.ItemDef) -> bool:
	return _village.get_resource(item.cost_type) >= item.cost


## Updates the stats of a result for the summary.
func _count(name: String) -> void:
	_stats[name] = int(_stats.get(name, 0)) + 1


# ---------------------------------------------------------------------------
# The actions of the village
# ---------------------------------------------------------------------------

func _buy_item() -> bool:
	var items: Array = []
	if _rng.randf() < 0.3:
		for category in STORE_CATEGORIES:
			items.append_array(_store.items(category, _village.race, _village.get_level(), _now).filter(func(item: GameConfig.ItemDef) -> bool: return item.id in SPECIAL_BUILDINGS and _affordable(item)))
	if items.is_empty():
		var category: int = _pick(STORE_CATEGORIES)
		items = _store.items(category, _village.race, _village.get_level(), _now).filter(func(item: GameConfig.ItemDef) -> bool: return _affordable(item) and not item.is_unit())
	if items.is_empty():
		return false
	var item: GameConfig.ItemDef = _pick(items)
	var tile := _free_tile_for(item)
	if tile == Village.ANY_TILE:
		return false
	var frame := _rng.randi_range(0, maxi(item.max_frame, 1) - 1)
	_note("%s(%d) at %s frame %d" % [item.name, item.id, tile, frame])
	var xp := _village.get_xp()
	var gold_before := _village.get_resource(item.cost_type)
	var snapshot := _snapshot()
	var goals := _village.goal_ids("rewarded").size()
	var result := _village.buy(item, tile, _now, frame)
	if result == Village.Placement.OK:
		_count("bought")
		if _village.get_xp() - xp != item.xp:
			_fault("buying %s gave %d XP, the item says %d" % [item.name, _village.get_xp() - xp, item.xp], "buyxp%d" % item.id)
		var spent := gold_before - _village.get_resource(item.cost_type)
		# A new level or a completed goal gives a reward, which changes the resource.
		if spent != item.cost and _village.get_level() == _known_level and _village.goal_ids("rewarded").size() == goals:
			_fault("buying %s took %d %s, the cost is %d" % [item.name, spent, item.cost_type, item.cost], "buycost%d" % item.id)
	else:
		_expect_unchanged(snapshot, "buy %s -> %d" % [item.name, result])
	return result == Village.Placement.OK


func _collect(hurry: bool) -> bool:
	var producers := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.is_producer(placed))
	if producers.is_empty():
		return false
	var placed: Village.PlacedItem = _pick(producers)
	_note("%s at %s" % [_item_def(placed).name, placed.tile])
	if hurry:
		if not _village.can_hurry(placed, _now):
			return false
	elif _village.seconds_to_ready(placed, _now) != 0:
		return false
	var snapshot := _snapshot()
	var item := _item_def(placed)
	var xp := _village.get_xp()
	var result := _village.hurry(placed, _now) if hurry else _village.collect(placed, _now)
	if result == Village.Production.OK:
		_count("collected")
		if placed.item_id == Village.TREASURE_MINE:
			var found := _village.find_collectible(true, _rng)
			if found != Vector2i.ZERO:
				_village.add_collectible(found)
		elif _village.get_xp() - xp < item.collect_xp and _village.get_level() == _known_level:
			_fault("collecting from %s gave %d XP, the item says %d" % [item.name, _village.get_xp() - xp, item.collect_xp], "collectxp%d" % item.id)
	elif result == Village.Production.FARM_REMOVED:
		_count("farms removed")
	else:
		_expect_unchanged(snapshot, "collect %s -> %d" % [item.name, result])
	return result == Village.Production.OK or result == Village.Production.FARM_REMOVED


func _start_work() -> bool:
	var mills := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.needs_work_time(placed))
	if mills.is_empty():
		return false
	var placed: Village.PlacedItem = _pick(mills)
	if _village.needs_units(placed):
		# A mill works only with a villager in it.
		var workers := _own_units().filter(func(unit: Village.PlacedItem) -> bool: return _village.can_enter(unit, placed))
		if workers.is_empty() or _village.push_unit(_pick(workers), placed, _now) != Village.Placement.OK:
			return false
	var minutes := _rng.randi_range(0, Village.WORK_MINUTES.size() - 1)
	_note("%s at %s work %d" % [_item_def(placed).name, placed.tile, minutes])
	var snapshot := _snapshot()
	var result := _village.start_work(placed, minutes, _now)
	if result != Village.Production.OK:
		_expect_unchanged(snapshot, "start_work -> %d" % result)
	return result == Village.Production.OK


func _train() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.trained_unit(placed) != null and placed.item_id != Village.SOUL_MIXER)
	if buildings.is_empty():
		return false
	var building: Village.PlacedItem = _pick(buildings)
	var unit := _village.trained_unit(building)
	_note("%s at %s trains %s" % [_item_def(building).name, building.tile, unit.name])
	var snapshot := _snapshot()
	var queued := _village.queued_units(building)
	var result := _village.train(building, _now)
	if result == Village.Training.OK:
		_count("training started")
		if _village.queued_units(building) != queued + 1:
			_fault("training did not add one unit to the queue of %s" % _item_def(building).name, "queue%d" % building.item_id)
		# The player changes their mind, or pays to finish the training.
		var roll := _rng.randf()
		if roll < 0.15 and _village.unqueue_unit(building) == Village.Training.OK:
			_count("trainings cancelled")
		elif roll < 0.3 and _village.speed_up_training(building, _now) == Village.Training.OK:
			_count("trainings sped up")
			var unit_out := _village.complete_training(building, _now)
			while unit_out != null:
				unit_out = _village.complete_training(building, _now)
	else:
		_expect_unchanged(snapshot, "train %s -> %d" % [unit.name, result])
	return result == Village.Training.OK


func _speed_up() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.queued_units(placed) > 0 and placed.item_id != Village.SOUL_MIXER)
	if buildings.is_empty():
		return false
	var building: Village.PlacedItem = _pick(buildings)
	_note("%s at %s" % [_item_def(building).name, building.tile])
	var snapshot := _snapshot()
	var result := _village.speed_up_training(building, _now)
	if result == Village.Training.OK:
		var unit := _village.complete_training(building, _now)
		while unit != null:
			unit = _village.complete_training(building, _now)
		_count("trainings sped up")
	else:
		_expect_unchanged(snapshot, "speed_up -> %d" % result)
	return result == Village.Training.OK


func _unqueue() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.queued_units(placed) > 0 and placed.item_id != Village.SOUL_MIXER)
	if buildings.is_empty():
		return false
	var building: Village.PlacedItem = _pick(buildings)
	_note("%s at %s" % [_item_def(building).name, building.tile])
	return _village.unqueue_unit(building) == Village.Training.OK


func _sell() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.can_sell(placed))
	if buildings.size() < 12 or _rng.randf() < 0.4:
		return false
	var placed: Village.PlacedItem = _pick(buildings)
	var item := _item_def(placed)
	_note("%s at %s" % [item.name, placed.tile])
	var units_inside := _village.units_in(placed)
	var units_before := _village.items.size()
	var resource := _village.get_resource(item.cost_type)
	var result := _village.sell(placed, _now)
	if result != Village.Placement.OK:
		return false
	_count("sold")
	if _village.get_resource(item.cost_type) < resource + VillageMap.sell_refund(item) and item.cost_type != "c":
		_fault("selling %s gave less than the refund %d" % [item.name, VillageMap.sell_refund(item)], "sellrefund%d" % item.id)
	if _village.items.size() < units_before - 1 and units_inside.is_empty():
		_fault("selling %s removed more than the building" % item.name, "sellmore%d" % item.id)
	return true


func _move() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.can_move(placed))
	if buildings.is_empty():
		return false
	var placed: Village.PlacedItem = _pick(buildings)
	var item := _item_def(placed)
	var tile := _free_tile_for(item, placed)
	if tile == Village.ANY_TILE:
		return false
	var frame := _rng.randi_range(0, maxi(item.max_frame, 1) - 1)
	_note("%s from %s to %s frame %d" % [item.name, placed.tile, tile, frame])
	var snapshot := _snapshot()
	var result := _village.move(placed, tile, frame)
	if result == Village.Placement.OK:
		_count("moved")
		if placed.tile != tile:
			_fault("a move to %s left the item at %s" % [tile, placed.tile], "move")
	else:
		_expect_unchanged(snapshot, "move -> %d" % result)
	return result == Village.Placement.OK


func _rotate() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.can_rotate(placed))
	if buildings.is_empty():
		return false
	var placed: Village.PlacedItem = _pick(buildings)
	_note("%s at %s" % [_item_def(placed).name, placed.tile])
	return _village.rotate(placed) == Village.Placement.OK


func _store_item() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.can_store(placed))
	if buildings.is_empty():
		return false
	var placed: Village.PlacedItem = _pick(buildings)
	_note("%s at %s" % [_item_def(placed).name, placed.tile])
	var stored: int = _village.stored_items().get(placed.item_id, 0)
	var snapshot := _snapshot()
	var result := _village.store_item(placed, _now)
	if result == Village.Placement.OK:
		_count("stored")
		if _village.stored_items().get(placed.item_id, 0) != stored + 1:
			_fault("storing %s did not add it to the item store" % _item_def(placed).name, "store%d" % placed.item_id)
	else:
		_expect_unchanged(snapshot, "store_item -> %d" % result)
	return result == Village.Placement.OK


func _place_stored() -> bool:
	var stored := _village.stored_items()
	if stored.is_empty():
		return false
	var id: int = _pick(stored.keys())
	var item := _config.get_item(id)
	if item == null or item.is_unit():
		return false
	var tile := _free_tile_for(item)
	if tile == Village.ANY_TILE:
		return false
	_note("%s at %s" % [item.name, tile])
	var snapshot := _snapshot()
	var result := _village.place_stored(item, tile, _now, 0)
	if result == Village.Placement.OK:
		_count("placed from store")
		if _village.stored_items().get(id, 0) != stored[id] - 1:
			_fault("placing %s did not take it from the item store" % item.name, "place%d" % id)
	else:
		_expect_unchanged(snapshot, "place_stored -> %d" % result)
	return result == Village.Placement.OK


func _buy_land() -> bool:
	var areas := VillageMap.LAND_FOR_SALE.filter(func(area: int) -> bool: return _village.can_buy_land(area))
	if areas.is_empty():
		return false
	var area: int = _pick(areas)
	var with_cash := _rng.randf() < 0.5
	_note("area %d cash=%s" % [area, with_cash])
	var snapshot := _snapshot()
	var result := _village.buy_land(area, with_cash, _village.neighbour_ids.size())
	if result == Village.Placement.OK:
		_count("land bought")
		if not area in _village.owned_land:
			_fault("bought land area %d is not owned" % area, "land")
	else:
		_expect_unchanged(snapshot, "buy_land -> %d" % result)
	return result == Village.Placement.OK


func _unit_walk() -> bool:
	var units := _own_units()
	if units.is_empty():
		return false
	var unit: Village.PlacedItem = _pick(units)
	var tile := _village.random_free_tile_near(unit.tile, 6, _rng)
	if tile == Village.ANY_TILE:
		return false
	_note("%s from %s to %s" % [_item_def(unit).name, unit.tile, tile])
	var result := _village.move_unit(unit, tile, _rng.randi_range(0, 7))
	return result == Village.Placement.OK


func _unit_enter() -> bool:
	var units := _own_units()
	if units.is_empty():
		return false
	var unit: Village.PlacedItem = _pick(units)
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.can_enter(unit, placed))
	if buildings.is_empty():
		return false
	var building: Village.PlacedItem = _pick(buildings)
	_note("%s into %s at %s" % [_item_def(unit).name, _item_def(building).name, building.tile])
	var snapshot := _snapshot()
	var mounts := _village.can_mount(unit, building)
	if mounts:
		var stand := unit.tile
		var mounted := _village.mount(unit, building, stand, _now)
		_count("mounted")
		return mounted != null
	var result := _village.push_unit(unit, building, _now)
	if result == Village.Placement.OK:
		_count("units entered")
	else:
		_expect_unchanged(snapshot, "push_unit -> %d" % result)
	return result == Village.Placement.OK


func _unit_harvest() -> bool:
	var units := _own_units().filter(func(unit: Village.PlacedItem) -> bool: return _item_def(unit).subcat_functional == VillageUnits.SUBCAT_PEASANT)
	if units.is_empty():
		return false
	var unit: Village.PlacedItem = _pick(units)
	var resources := _buildings(func(placed: Village.PlacedItem) -> bool: return _village.can_harvest(unit, placed))
	if resources.is_empty():
		return false
	var resource: Village.PlacedItem = _pick(resources)
	_note("%s harvests %s at %s" % [_item_def(unit).name, _item_def(resource).name, resource.tile])
	var harvesters := _rng.randi_range(1, 3)
	var regrowth := _village.harvest(resource, harvesters, _now)
	_count("harvests")
	var found := _village.find_collectible(false, _rng)
	if found != Vector2i.ZERO:
		_village.add_collectible(found)
	if resource in _village.items:
		_fault("the harvested %s is still on the map" % _item_def(resource).name, "harvest%d" % resource.item_id)
	return true


func _capture() -> bool:
	var animals := _village.items.filter(func(placed: Village.PlacedItem) -> bool: return _village.is_wild_animal(placed))
	var units := _own_units()
	if animals.is_empty() or units.is_empty():
		return false
	var animal: Village.PlacedItem = _pick(animals)
	var unit: Village.PlacedItem = _pick(units)
	if not _village.can_capture(unit, unit.tile, animal):
		# The unit walks next to the animal first.
		var tile := _village.random_free_tile_near(animal.tile, 1, _rng)
		if tile == Village.ANY_TILE or _village.move_unit(unit, tile, 0) != Village.Placement.OK or not _village.can_capture(unit, unit.tile, animal):
			return false
	_note("%s captures %s at %s" % [_item_def(unit).name, _item_def(animal).name, animal.tile])
	_village.capture(animal)
	_count("captured")
	var home := _village.animal_home(animal)
	if home != null and _village.can_enter(animal, home):
		_village.push_unit(animal, home, _now)
	return true


func _mount() -> bool:
	return _unit_enter()


func _pop_unit() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return not _village.units_in(placed).is_empty() and placed.item_id != Village.SOUL_MIXER)
	if buildings.is_empty():
		return false
	var building: Village.PlacedItem = _pick(buildings)
	var inside := _village.units_in(building)
	_note("%s at %s index 0 of %d" % [_item_def(building).name, building.tile, inside.size()])
	var snapshot := _snapshot()
	var unit := _village.pop_unit(building, 0, _now)
	if unit == null:
		_expect_unchanged(snapshot, "pop_unit")
		return false
	_count("units out")
	return true


func _warehouse() -> bool:
	var warehouses := _buildings(func(placed: Village.PlacedItem) -> bool: return placed.item_id == VillageUnits.UNIT_WAREHOUSE)
	if warehouses.is_empty():
		return false
	var warehouse: Village.PlacedItem = _pick(warehouses)
	var stored := _village.warehoused_units()
	if not stored.is_empty() and _rng.randf() < 0.5:
		var unit_id: int = _pick(stored.keys())
		_note("out %d" % unit_id)
		return _village.place_warehoused(warehouse, unit_id, _now) == Village.Placement.OK
	if _rng.randf() < 0.2:
		return _village.buy_warehouse_slot() == Village.Placement.OK
	var units := _own_units().filter(func(unit: Village.PlacedItem) -> bool: return _village.can_enter(unit, warehouse))
	if units.is_empty():
		return false
	var unit: Village.PlacedItem = _pick(units)
	_note("in %s" % _item_def(unit).name)
	return _village.push_unit(unit, warehouse, _now) == Village.Placement.OK


func _sacrifice() -> bool:
	var altars := _buildings(func(placed: Village.PlacedItem) -> bool: return placed.item_id == Village.SACRIFICE_ALTAR)
	if altars.is_empty():
		return false
	var altar: Village.PlacedItem = _pick(altars)
	var units := _own_units().filter(func(unit: Village.PlacedItem) -> bool: return _village.can_enter(unit, altar))
	if units.is_empty():
		return false
	var unit: Village.PlacedItem = _pick(units)
	_note("%s" % _item_def(unit).name)
	var result := _village.push_unit(unit, altar, _now)
	if result == Village.Placement.OK:
		_now += 2
		_village.complete_sacrifice(altar, _now)
		_count("sacrifices")
	return result == Village.Placement.OK


## A random action of the panel of a special building, as the buttons of the HUD give it.
func _special_building() -> bool:
	var buildings := _buildings(func(placed: Village.PlacedItem) -> bool: return not _specials.describe(SpecialActions.View.BUILDING, placed, _now)[1].is_empty())
	if buildings.is_empty():
		return false
	var building: Village.PlacedItem = _pick(buildings)
	return _run_panel(SpecialActions.View.BUILDING, building)


func _panel_action(view: SpecialActions.View) -> bool:
	return _run_panel(view, null)


func _run_panel(view: SpecialActions.View, building: Village.PlacedItem) -> bool:
	var panel := _specials.describe(view, building, _now)
	var actions: Array = panel[1].filter(func(action: Array) -> bool: return action.size() < 3 or action[2])
	# Some actions are offered although they are not possible; the player may click them too.
	if _rng.randf() < 0.1:
		actions = panel[1]
	if actions.is_empty():
		return false
	var action: Array = _pick(actions)
	var id: String = action[0]
	var name := _item_def(building).name if building != null else str(view)
	_note("%s %s" % [name, id])
	if id in ["spells", "sail", "fly"]:
		return false
	if id.begins_with("place:"):
		return _place_stored()
	var snapshot := _snapshot()
	var outcome := _specials.run(id, building, _now)
	if outcome.changed:
		_count("panel: " + id.get_slice(":", 0))
		if outcome.reload:
			_reload_map()
		if outcome.redraw:
			pass
		if id.begins_with("temple_take") or id.begins_with("nest_take") or id.begins_with("rider_take"):
			_count("units from buildings")
	elif outcome.place == null:
		_expect_unchanged(snapshot, "panel %s" % id)
	return outcome.changed


func _market() -> bool:
	var market := _village.market()
	if market == null:
		return false
	return _run_panel(SpecialActions.View.BUILDING, market)


## Loads the saved village again, as the client does after a Time Machine or a Weather Machine.
func _reload_map() -> void:
	_save()
	var loaded := Village.load_from_file(_path, _config, _town)
	if loaded == null:
		_fault("the village cannot be loaded again after a reload")
		return
	_attach(loaded)


func _reload() -> bool:
	_reload_map()
	return true


func _travel() -> bool:
	if not _village.has_second_town():
		return false
	_save()
	_town = 1 - _town
	_note("to town %d" % _town)
	var loaded := Village.load_from_file(_path, _config, _town)
	if loaded == null:
		_fault("the town %d cannot be loaded" % _town)
		_town = 1 - _town
		return false
	_attach(loaded)
	_count("travels")
	return true


func _second_town() -> bool:
	if _village.has_second_town() or _village.get_level() < Village.SECOND_TOWN_LEVEL:
		return false
	var with_cash := _rng.randf() < 0.5
	var snapshot := _snapshot()
	var result := _village.buy_second_town(with_cash, _now)
	_note("cash=%s -> %d" % [with_cash, result])
	if result != Village.Placement.OK:
		_expect_unchanged(snapshot, "buy_second_town -> %d" % result)
		return false
	_count("second town")
	return _travel()


func _rename() -> bool:
	var names := ["Camelot", "ab", "  Empire ", "Lo ng Name Of An Empire", "Ok 12", "x!y", ""]
	var new_name: String = _pick(names)
	_note("'%s'" % new_name)
	var snapshot := _snapshot()
	var result := _village.rename(new_name)
	if result != Village.Placement.OK:
		_expect_unchanged(snapshot, "rename '%s'" % new_name)
	return result == Village.Placement.OK


func _daily_bonus() -> bool:
	var shown := _village.start_daily_bonus(_now)
	_count("daily bonus checks")
	if shown.get("shown", false):
		_take_daily_bonus_unit()
	return true


func _unit_collection() -> bool:
	var open := _config.unit_collections.filter(func(collection: Dictionary) -> bool: return _unit_collections.is_complete(collection) and not _unit_collections.is_claimed(collection))
	if open.is_empty():
		return false
	var collection: Dictionary = _pick(open)
	_note("collection %s" % collection["id"])
	var result := _unit_collections.claim(collection)
	if result == Village.Placement.OK:
		_count("unit collections claimed")
	return result == Village.Placement.OK


func _offers() -> bool:
	var roll := _rng.randf()
	if roll < 0.3:
		if not _village.first_offer_shown(_now):
			return false
		_village.open_first_offer(_now)
		_note("first offer")
		return _village.buy_first_offer(_now) == Village.Placement.OK
	var packs := _config.news_packs()
	if packs.is_empty():
		return false
	var pack: Dictionary = _pick(packs)
	var choice := _rng.randi_range(0, 2)
	_note("pack %s choice %d" % [pack["id"], choice])
	var price := _village.offer_pack_price(pack, choice)
	if price < 0 or _village.get_resource("c") < price:
		return false
	var units := _village.buy_offer_pack(pack, choice, _rng)
	_count("offer packs")
	return true


# ---------------------------------------------------------------------------
# Spells, shields, neighbours
# ---------------------------------------------------------------------------

func _spell_shop() -> bool:
	if _village.get_level() < Village.SPELL_BOOK_LEVEL and _village.race != "t":
		return false
	var spell: GameConfig.SpellDef = _pick(_config.spells)
	var with_cash := _rng.randf() < 0.3
	if _rng.randf() < 0.4:
		_note("mana cash=%s" % with_cash)
		var snapshot := _snapshot()
		var result := _village.buy_mana(with_cash)
		if result != Village.Placement.OK:
			_expect_unchanged(snapshot, "buy_mana")
		return result == Village.Placement.OK
	_note("%s cash=%s" % [spell.name, with_cash])
	var snapshot := _snapshot()
	var result := _village.buy_spell(spell, with_cash)
	if result == Village.Placement.OK:
		_count("spells bought")
	else:
		_expect_unchanged(snapshot, "buy_spell %s -> %d" % [spell.name, result])
	return result == Village.Placement.OK


func _shield() -> bool:
	if _village.get_level() < 5 or _config.pvp_shields.is_empty():
		return false
	var shield: Dictionary = _pick(_config.pvp_shields)
	_note("shield %s" % shield["id"])
	var snapshot := _snapshot()
	var result := _village.buy_shield(int(shield["id"]), _now)
	if result != Village.Placement.OK:
		_expect_unchanged(snapshot, "buy_shield -> %d" % result)
	else:
		_count("shields")
	return result == Village.Placement.OK


func _visit_neighbour() -> bool:
	var entries := _neighbours.neighbours(_village.player_id())
	if entries.is_empty():
		return false
	var entry: Dictionary = _pick(entries)
	var pid: String = entry["pid"]
	var neighbour := _neighbours.load_village(pid, _now)
	if neighbour == null:
		_fault("the village of the neighbour %s cannot be loaded" % pid, "neighbour" + pid)
		return false
	_note("visit %s level %d" % [entry["name"], entry["level"]])
	var helpable := neighbour.items.filter(func(placed: Village.PlacedItem) -> bool: return VillageSocial.is_assistable(_config.get_item(placed.item_id)))
	var clicks := mini(helpable.size(), _rng.randi_range(0, 7))
	if _village.can_assist(pid, _now) and clicks > 0:
		var honour := _village.honour()
		_village.assist_neighbour(pid, clicks, _now)
		_count("neighbours helped")
		if _village.can_assist(pid, _now):
			_fault("the neighbour %s can be helped again at once" % pid, "assist-again")
		if clicks >= VillageSocial.ASSIST_CLICKS and _village.honour() != honour + _config.honour_help_friend:
			_fault("%d helps gave %d honour" % [clicks, _village.honour() - honour], "assist-honour")
	_count("visits")
	return true


## The server writes the help of a neighbour into the save of the player.
func _server_assist() -> bool:
	var entries := _neighbours.neighbours(_village.player_id())
	var helpable := _village.items.filter(func(placed: Village.PlacedItem) -> bool: return VillageSocial.is_assistable(_item_def(placed)))
	if entries.is_empty() or helpable.is_empty():
		return false
	var pid: String = _pick(entries)["pid"]
	var map: Dictionary = _village._map
	if not map.get("receivedAssists") is Dictionary:
		map["receivedAssists"] = {}
	var list := []
	for placed in helpable.slice(0, 5):
		list.append([placed.tile.x, placed.tile.y, placed.item_id])
	map["receivedAssists"][pid] = list
	_note("from %s for %d buildings" % [pid, list.size()])
	return true


func _accept_assist() -> bool:
	var assists := _village.received_assists()
	if assists.is_empty():
		return false
	var pid: String = _pick(assists.keys())
	if _rng.randf() < 0.3:
		_village.decline_assist(pid)
		_note("decline %s" % pid)
		return true
	var helped := _village.accept_assist(pid)
	_note("accept %s for %d buildings" % [pid, helped.size()])
	_count("assists accepted")
	if _village.received_assists().has(pid):
		_fault("the help of %s stays in the save after it was accepted" % pid, "assist-stays")
	return true


## Another player attacked this one: the server writes the attack into the save.
func _being_attacked() -> bool:
	var entries := _neighbours.neighbours(_village.player_id())
	if entries.is_empty() or _village.get_level() < 5:
		return false
	var entry: Dictionary = _pick(entries)
	var won := _rng.randf() < 0.6
	var loot := {"g": _rng.randi_range(0, 5000), "w": _rng.randi_range(0, 500), "s": _rng.randi_range(0, 500), "f": _rng.randi_range(0, 500)}
	_note("by %s won=%s" % [entry["name"], won])
	var shield := _village.shield_seconds(_now)
	_village.receive_attack({"name": entry["name"], "level": entry["level"], "id": entry["pid"]}, won, loot, _now)
	if _village.shield_seconds(_now) < shield:
		_fault("an attack on the player shortened the shield", "attack-shield")
	_count("attacks received")
	return true


func _town_quest() -> bool:
	if _town_quests.is_active():
		var open := _village.items.filter(func(placed: Village.PlacedItem) -> bool: return _town_quests.is_open(placed))
		if open.is_empty():
			return false
		var placed: Village.PlacedItem = _pick(open)
		_note("collect %s at %s" % [_item_def(placed).name, placed.tile])
		var done := not _town_quests.collect(placed, _now).is_empty()
		if done:
			_count("town quest items")
		return done
	return false


## The Island Forge: the items that the event gives, their prices and the prizes.
func _forge_action() -> bool:
	if _forge == null or not _forge.island_shown(_now) or _village.get_level() < IslandForge.MIN_LEVEL or _village.race != "h":
		return _skip("forge: not running or level")
	var before := _forge.progress()
	var snapshot := _snapshot()
	var roll := _rng.randf()
	var result := false
	if roll < 0.25:
		result = _forge.hammer(_now)
		_note("hammer")
	elif roll < 0.5:
		var entry: Dictionary = _pick(_forge.items())
		_note("buy item %d" % entry["id"])
		var placement := _forge.buy(entry["id"], _now)
		result = placement == Village.Placement.OK
		if not result:
			_expect_unchanged(snapshot, "forge buy %d -> %d" % [entry["id"], placement])
	elif roll < 0.6:
		var entry: Dictionary = _pick(_forge.items())
		_note("speed up item %d" % entry["id"])
		var placement := _forge.speed_up(entry["id"], _now)
		result = placement == Village.Placement.OK
		if not result:
			_expect_unchanged(snapshot, "forge speed_up %d -> %d" % [entry["id"], placement])
	elif roll < 0.78:
		var enemy: GameConfig.ItemDef = _pick(_config.items().filter(func(item: GameConfig.ItemDef) -> bool: return item.is_unit() and item.race != _village.race))
		result = _forge.enemy_killed(enemy, _rng.randf() < 0.5, _now, _rng)
		_note("enemy killed")
	elif roll < 0.88:
		result = _forge.collected(Village.WORK_MINUTES[_rng.randi_range(0, 3)], _now, _rng)
		_note("collected")
	elif roll < 0.97:
		var prize: Array = _pick(_forge.prizes())
		_note("prize %d" % prize[1])
		var placement := _forge.take_prize(prize[1])
		result = placement == Village.Placement.OK
		if not result:
			_expect_unchanged(snapshot, "forge take_prize %d -> %d" % [prize[1], placement])
	else:
		_note("buy all for %d" % _forge.pack_price())
		result = not _forge.buy_all().is_empty()
	if _forge.progress() < before - 0 and _village.forge_prizes_given().is_empty():
		_fault("the forge progress went down from %d to %d" % [before, _forge.progress()], "forge-progress")
	if _forge.progress() > _forge.total():
		_fault("the forge has %d items, the total is %d" % [_forge.progress(), _forge.total()], "forge-total")
	if result:
		_count("forge actions")
	return result


func _bad_input() -> bool:
	# Calls that a player cannot make with the screens, but that a damaged save or a late click can cause.
	var item: GameConfig.ItemDef = _pick(_config.items())
	var snapshot := _snapshot()
	var snapshot_has_stored := _village.stored_items().has(item.id)
	var roll := _rng.randi_range(0, 5)
	var result := Village.Placement.OK
	match roll:
		0:
			result = _village.buy(item, Vector2i(-3, _rng.randi_range(0, 99)), _now, 0)
		1:
			result = _village.buy(item, Vector2i(_rng.randi_range(0, 99), 140), _now, 0)
		2:
			result = _village.buy(item, _random_tile(), _now, 99)
		3:
			var placed: Variant = _pick(_village.items)
			if placed != null:
				result = _village.sell(placed, _now) if _item_def(placed).is_unit() else Village.Placement.NOT_ALLOWED
		4:
			result = _village.buy_land(99, true, 0)
		5:
			# Only an item that the item store holds can be placed from it.
			result = _village.place_stored(item, _random_tile(), _now, 0)
			if result == Village.Placement.OK and snapshot_has_stored:
				_note("(the item store had it)")
				return true
	_note("case %d item %d -> %d" % [roll, item.id, result])
	if result != Village.Placement.OK:
		_expect_unchanged(snapshot, "bad input case %d" % roll)
		return true
	_fault("a wrong call was accepted: case %d with item %d" % [roll, item.id], "badinput%d" % roll)
	return true


# ---------------------------------------------------------------------------
# Battles
# ---------------------------------------------------------------------------

## The player's simple orders: all living units attack the enemy nearest to their centre.
func _order_units(sim: BattleSim) -> void:
	var units: Array[BattleFighter] = []
	var enemies: Array[BattleFighter] = []
	for fighter in sim.fighters:
		if fighter.dead:
			continue
		if fighter.team == BattleFighter.Team.PLAYER and fighter.is_unit():
			units.append(fighter)
		elif fighter.team == BattleFighter.Team.ENEMY:
			enemies.append(fighter)
	if units.is_empty() or enemies.is_empty():
		return
	var centre := Vector2.ZERO
	for unit in units:
		centre += Vector2(unit.tile)
	centre /= units.size()
	var best: BattleFighter = enemies[0]
	for enemy in enemies:
		if Vector2(enemy.tile).distance_squared_to(centre) < Vector2(best.tile).distance_squared_to(centre):
			best = enemy
	sim.order(units, best.tile)


## Casts a spell that the village has, on the enemy or on the own units.
func _cast_spell(sim: BattleSim) -> void:
	var uses := _village.spell_uses()
	if uses.is_empty() or _rng.randf() > 0.25:
		return
	var spell := _config.get_spell(_pick(uses.keys()))
	if spell == null or not BattleSpell.is_in_port(spell.id) or _village.get_resource("m") < spell.mana:
		return
	var team := BattleFighter.Team.PLAYER if spell.target == 1 else BattleFighter.Team.ENEMY
	var targets: Array[BattleFighter] = sim.fighters.filter(func(fighter: BattleFighter) -> bool: return fighter.team == team and not fighter.dead)
	if targets.is_empty():
		return
	var tile: Vector2i = (_pick(targets) as BattleFighter).tile
	var level := _village.use_spell(spell)
	if level == 0:
		return
	var created := BattleSpell.create(spell, _config, _spell_graphics.get(spell.img_name, {}))
	if created == null:
		return
	created.cast(sim, tile, level)
	_count("spells cast")


## Runs a battle until finished.call() is true or the frames are used up. Returns the frames.
func _fight(sim: BattleSim, update: Callable, finished: Callable, max_frames: int) -> int:
	var frames := 0
	while frames < max_frames and not finished.call():
		if frames % ORDER_INTERVAL == 0:
			_order_units(sim)
			if frames % (ORDER_INTERVAL * 4) == 0:
				_cast_spell(sim)
		sim.step()
		update.call()
		frames += 1
	_battle_frames += frames
	return frames


func _quest() -> bool:
	var army := _village.quest_army()
	if army.is_empty():
		return _skip("quest: no army")
	var book := QuestBook.new(_village, _config)
	var open := book.islands().filter(func(id: String) -> bool: return book.refusal(id, _now) == QuestBook.Refusal.NONE)
	if open.is_empty():
		return _skip("quest: no island open (limit or locked)")
	# An island with teams needs a team that meets its groups; the player chooses another island otherwise.
	var places: Array[int] = []
	for choice in QuestTeam.choices(army, _config):
		for i in choice[1]:
			if places.size() < QuestBattle.TEAM_SIZE:
				places.append(choice[0])
	var team_units := {}
	for id in places:
		team_units[id] = int(team_units.get(id, 0)) + 1
	open = open.filter(func(id: String) -> bool: return not QuestIsland.find(id).team or QuestTeam.meets_groups(QuestIsland.find(id), team_units, _config))
	if open.is_empty():
		return _skip("quest: no team meets the groups of the open islands")
	# The player mostly plays the newest island, and sometimes an old one.
	var quest_id: String = open[open.size() - 1] if _rng.randf() < 0.6 else _pick(open)
	var island := QuestIsland.find(quest_id)
	var team := army
	if island.team:
		team = team_units
		places.resize(QuestBattle.TEAM_SIZE)
		_village.set_attack_team("quest", places, 0)
	var map := Village.load_from_file(_data.path_join("quests/%s.save.json" % quest_id), _config)
	if map == null:
		_fault("the map of the quest %s cannot be loaded" % quest_id, "questmap" + quest_id)
		return false
	var stars := _rng.randi_range(1, book.max_stars(quest_id))
	_note("island %s %s stars %d army %d" % [quest_id, island.title(_config), stars, QuestTeam.size(team)])
	var quest := QuestBattle.create(island, map, team, _config, _village.quest_rank(quest_id), null, _rng, _village.get_level(), _village.race)
	# A lambda that holds the quest would keep it alive through the signal of the quest itself.
	var weak: WeakRef = weakref(quest)
	quest.collectable_opened.connect(func(item: BattleFighter) -> void: weak.get_ref().collect(item))
	quest.treasure_opened.connect(func() -> void:
		var open_quest: QuestBattle = weak.get_ref()
		for fighter in open_quest.sim.fighters.filter(open_quest.is_treasure):
			open_quest.collect(fighter))
	_goals.watch_battle(quest.sim)
	quest.sim.spell_uses = _village.spell_uses()
	_village.start_quest(quest_id, _now)
	quest.start(stars)
	var retreat_at := _rng.randi_range(600, QUEST_FRAMES) if _rng.randf() < 0.1 else QUEST_FRAMES
	var frames := _fight(quest.sim, quest.update, quest.is_finished, retreat_at)
	if not quest.is_finished():
		quest.retreat()
	var result := quest.result()
	var old_level := _village.get_level()
	var gold := _village.get_resource("g")
	for found in quest.collectibles:
		_village.add_collectible(found)
	_village.end_quest(result)
	if quest.is_won():
		_won_quests += 1
	else:
		_lost_quests += 1
	_count("quests played")
	_log.store_line("  quest %s stars %d won=%s frames=%d level %d -> %d" % [quest_id, stars, quest.is_won(), frames, old_level, _village.get_level()])
	quest.sim.release()  # As BattleView does when a battle screen closes.
	_init_map()
	if frames >= retreat_at and not quest.is_won() and not result["voluntary_end"]:
		_fault("the quest %s did not end in %d frames and was not withdrawn" % [quest_id, retreat_at], "questend")
	return true


func _pvp() -> bool:
	if _village.get_level() < VillageSocial.PVP_LEVEL:
		return _skip("pvp: level")
	var army := _village.quest_army()
	if army.is_empty():
		return _skip("pvp: no army")
	var cost := _village.pvp_search_cost()
	if _village.get_resource("g") < cost:
		return _skip("pvp: no gold")
	var snapshot := _snapshot()
	if _village.pay_pvp_search() != Village.Placement.OK:
		_expect_unchanged(snapshot, "pay_pvp_search")
		return false
	var pid := _neighbours.find_enemy(_village.player_id(), _village.get_level(), _now, _rng)
	var enemy := _neighbours.load_village(pid, _now) if not pid.is_empty() else null
	if enemy == null:
		return true
	var loot := PvpBattle.loot_of(enemy, _village.get_level(), _config, _rng)
	_note("enemy %s level %d army %d" % [enemy.player_name(), enemy.get_level(), army.size()])
	_village.drop_shield()
	var battle := PvpBattle.create(enemy, army, loot, _config, null, _rng, _village.get_level())
	_goals.watch_battle(battle.sim)
	var start := Vector2i(_rng.randi_range(2, 97), 2 if _rng.randf() < 0.5 else 97)
	if _rng.randf() < 0.5:
		start = Vector2i(start.y, start.x)
	battle.place_army(start)
	var frames := _fight(battle.sim, battle.update, battle.is_finished, _config.pvp_seconds * FPS + PVP_EXTRA_FRAMES)
	if not battle.is_finished():
		battle.retreat()
		_fault("the PvP battle did not end in the time limit %d s" % _config.pvp_seconds, "pvpend")
	var result := battle.result()
	var old_level := _village.get_level()
	_village.end_pvp_attack(result)
	if not _neighbours.record_attack(pid, {"name": _village.player_name(), "level": old_level, "id": _village.player_id()}, result["won"], result["loot"], _now):
		_fault("the attack cannot be written into the village of %s" % pid, "recordattack")
	if result["won"]:
		_pvp_won += 1
	else:
		_pvp_lost += 1
	_count("pvp attacks")
	_log.store_line("  pvp %s won=%s frames=%d" % [pid, result["won"], frames])
	battle.sim.release()  # As BattleView does when a battle screen closes.
	_init_map()
	return true


func _survival() -> bool:
	if _village.get_level() < 20:
		return _skip("survival: level")
	var army := SurvivalBattle.army(_village.quest_army(), _config)
	if army.is_empty():
		return _skip("survival: no army")
	var map_id: String = _pick(SurvivalMap.IDS.slice(0, SurvivalMap.PLAYABLE))
	if _village.survival_lives(_now) <= 0:
		if _rng.randf() < 0.5 and _village.buy_survival_life() == Village.Placement.OK:
			_count("survival lives bought")
		else:
			return false
	var map := Village.load_from_file(_data.path_join("quests/%s.save.json" % map_id), _config)
	if map == null:
		_fault("the survival map %s cannot be loaded" % map_id, "survivalmap")
		return false
	var survival_map := SurvivalMap.find(map_id)
	if _village.survival_best_time(map_id) < 0:
		return false
	var survival := SurvivalBattle.create(survival_map, map, army, _config, null, _rng, _village.get_level())
	_note("map %s army %d" % [map_id, QuestTeam.size(army)])
	_goals.watch_battle(survival.sim)
	survival.sim.spell_uses = _village.spell_uses()
	_village.start_survival(_now)
	survival.start()
	var frames := _fight(survival.sim, survival.update, survival.is_finished, SURVIVAL_FRAMES)
	if not survival.is_finished():
		survival.sim.kill(survival.relic)
		for i in SurvivalBattle.END_DELAY_FRAMES + 2:
			survival.sim.step()
			survival.update()
	var seconds := survival.seconds()
	var reward := survival.reward()
	_village.end_survival(map_id, seconds, reward, _now)
	_survival_played += 1
	_count("survival plays")
	_log.store_line("  survival %s seconds=%d reward=%d frames=%d" % [map_id, seconds, reward, frames])
	survival.sim.release()  # As BattleView does when a battle screen closes.
	_init_map()
	return true


func _tournament() -> bool:
	if _village.get_level() < 15:
		return _skip("tournament: level")
	var army := _village.quest_army()
	if army.is_empty():
		return _skip("tournament: no army")
	var places: Array[int] = []
	var complex := 0
	for choice in QuestTeam.choices(army, _config):
		var def := _config.get_item(choice[0])
		if choice[0] in _config.tournament_units_not_allowed:
			continue
		for i in choice[1]:
			if places.size() >= QuestBattle.TEAM_SIZE:
				break
			if def.groups in ["dragon", "god", "colossus"]:
				if complex >= _config.tournament_max_complex_units:
					continue
				complex += 1
			places.append(choice[0])
	if places.is_empty():
		return false
	places.resize(QuestBattle.TEAM_SIZE)
	var formation := _rng.randi_range(0, TournamentBattle.FORMATIONS - 1)
	_village.set_attack_team("tournament", places, formation)
	var map := Village.load_from_file(_data.path_join("quests/%s.save.json" % _config.tournament_map), _config)
	if map == null:
		_fault("the tournament map cannot be loaded", "tourmap")
		return false
	var bot: Dictionary = _pick(_config.tournament_bots)
	var bot_places: Array[int] = bot["team"]
	_note("bot %s formation %d" % [bot["name"], formation])
	var battle := TournamentBattle.create(map, places, formation, bot_places, 0, _config, null, _rng, _village.get_level())
	_goals.watch_battle(battle.sim)
	battle.sim.spell_uses = _village.spell_uses()
	battle.start()
	_fight(battle.sim, battle.update, battle.is_finished, TOURNAMENT_FRAMES)
	if not battle.is_finished():
		battle.withdraw()
	_tournament_played += 1
	if battle.won:
		_tournament_won += 1
	_count("tournament matches")
	_log.store_line("  tournament won=%s score=%d" % [battle.won, battle.score()])
	battle.sim.release()  # As BattleView does when a battle screen closes.
	_init_map()
	return true


## A fight in the village, which starts by itself when enemies come near or an attack is due.
func _fight_due() -> bool:
	for group in _groups:
		if group.step_due():
			return true
	return VillageBattle.has_contact(_village, _groups, _config, func(_placed: Village.PlacedItem) -> bool: return false) and _positions() != _calm_positions


## A number for the tiles of all units and the number of items, as VillageEnemies keeps it: a fight that
## ended calm does not start again while nothing moved.
func _positions() -> int:
	var tiles := [_village.items.size()]
	for placed in _village.items:
		if _config.get_item(placed.item_id) != null and _config.get_item(placed.item_id).is_unit():
			tiles.append(placed.tile)
	for group in _groups:
		for attacker in group.attackers:
			tiles.append(attacker.tile)
	return tiles.hash()


func _village_fight() -> bool:
	var battle := VillageBattle.new(_village, _groups, _config, null, _rng, func(_placed: Village.PlacedItem) -> bool: return false)
	_groups = []
	_goals.watch_battle(battle.sim)
	var finished := func() -> bool: return battle.is_calm() and battle.sim.frame > 120
	var frames := _fight(battle.sim, battle.update, finished, FIGHT_FRAMES)
	_groups = battle.apply()
	_calm_positions = _positions()
	_fights += 1
	_log.store_line("  village fight frames=%d kills=%d losses=%d" % [frames, battle.kills, battle.losses])
	battle.sim.release()  # As BattleView does when a battle screen closes.
	_town_quests.update(_now)
	return true


# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

func _summary(msec: int) -> void:
	var kinds := {}
	for kind: String in _done:
		kinds[kind] = true
	for kind: String in _skipped:
		kinds[kind] = true
	print("== long_run summary seed=%d actions=%d time=%.1f min simulated=%.1f days" % [_seed, _action_no, msec / 60000.0, (_now - BASE_TIME) / 86400.0])
	var names := kinds.keys()
	names.sort()
	for kind: String in names:
		print("  %-18s done %5d  skipped %5d" % [kind, int(_done.get(kind, 0)), int(_skipped.get(kind, 0))])
	var stats := _stats.keys()
	stats.sort()
	for stat: String in stats:
		print("  stat %-26s %d" % [stat, int(_stats[stat])])
	print("  level %d xp %d items %d land %d | quests won %d lost %d | pvp won %d lost %d | survival %d | tournament %d (won %d) | village fights %d | battle frames %d" % [_village.get_level(), _village.get_xp(), _village.items.size(), _village.owned_land.size(), _won_quests, _lost_quests, _pvp_won, _pvp_lost, _survival_played, _tournament_played, _tournament_won, _fights, _battle_frames])
	print("  faults %d" % _faults.size())
	for text in _faults:
		print("  " + text)
	_save()
	_copy_final()


func _copy_final() -> void:
	DirAccess.copy_absolute(_path, _out.path_join("final.save.json"))
