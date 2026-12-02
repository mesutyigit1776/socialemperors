class_name BattleSim
extends RefCounted
## A battle without graphics: the rules of the original client, one frame at a
## time, at 30 frames per second. A view can draw it, and the checks can run it
## with a fixed random seed.
##
## The battle has the items of a map: units and buildings of the player, of
## the enemy, and neutral items such as trees. Units find enemies, walk to them,
## fight back and call their neighbours for help. Towers and castles shoot at
## enemies in their range. Healers heal the units of their side.
##
## Spells and abilities can stun, freeze, poison, enlarge and swallow fighters,
## protect an area with a shield, and summon units; see stun() and the functions
## after it. Not here yet: the spells themselves, the special attacks of most
## units, the scripts of the quests, and the rules of the game modes (what a
## dead unit or building gives or costs). The signals tell the other parts what
## happens.

## target lost damage points. critical: the attack was a critical hit.
signal hit(target: BattleFighter, attacker: BattleFighter, damage: int, critical: bool)
signal healed(target: BattleFighter, amount: int)
signal shot_fired(shot: BattleProjectile)
signal shot_landed(shot: BattleProjectile)
## fighter died. killer is null when no fighter killed it.
signal died(fighter: BattleFighter, killer: BattleFighter)
## The fighter left the map: a dead unit after DEAD_UNIT_FRAMES, or a destroyed building.
signal removed(fighter: BattleFighter)
signal added(fighter: BattleFighter)  ## An item came on the map after the start, see add_item().
## A state of the fighter changed, for example BattleFighter.frozen.
signal state_changed(fighter: BattleFighter)
## A magic particle of the client (MagicParticle) appears on tile after delay
## frames, see particle().
signal particle_added(type: int, tile: Vector2i, delay: int)
## The player earns gold during the battle (CMD_GOLD_STATUE_CONVERSION of the
## Golden Dynasty Dragon).
signal gold_earned(amount: int)
## The unit shows the graphic of another item now, see change_look().
signal look_changed(fighter: BattleFighter)
## An effect graphic of <data>/fx plays once on tile, see effect().
signal effect_played(graphic: String, tile: Vector2i)
## A unit made its own spell of the spell book, see cast_unit_spell().
signal spell_created(spell: BattleSpell)
## An attack pushed the unit through the air to its new tile, see push_in_air().
signal pushed(unit: BattleFighter, frames: int)
## The unit changes to new_team, see convert(). The signal comes before the
## change, as the client counts the unit as dead on its old side first.
signal converted(unit: BattleFighter, new_team: BattleFighter.Team)
## An ability plays a sound of the client (SoundEffect) after delay_ms, or
## after a short random wait when delay_ms is -1; see BattleSounds.
signal sound_played(effect: int, delay_ms: int)
## A spell flashes the unit white (highlightElement of the client); only the view uses it.
signal highlighted(unit: BattleFighter)
## A unit says a line in its speech bubble (IsoUnit.say); only the view uses it.
signal said(unit: BattleFighter, text: String)
## The client shows these values over the item as floating numbers (see
## NumberParticle): the damage and the absorbed part of a hit, a heal, or a
## text such as the name of a special attack. shift moves the start point on
## the screen.
signal numbers_shown(fighter: BattleFighter, values: Array, scale_factor: float, life: int, shift: Vector2)

## An item shows the number of a hit or a heal at most once in this number of
## frames (INTERVAL_FRAME_SHOW_PARTICLE_ATTACK of the client).
const NUMBER_INTERVAL := 15
## A critical hit shows its number larger.
const CRITICAL_NUMBER_SCALE := 1.3

## The eagle and the ships make a sound when they get an order to walk (setMove).
const MOVE_SOUNDS := {543: SoundEffect.MOVEMENT_EAGLE, 542: SoundEffect.MOVEMENT_SHIP, 582: SoundEffect.MOVEMENT_SHIP}
## A unit checks its attack every ATTACK_CHECK_FRAMES frames, and attacks when
## the frame is also a multiple of its attack interval.
const ATTACK_CHECK_FRAMES := 5
const ANIMATION_FRAMES := 2  ## The client updates the animation every 2 frames.
const MAX_ATTACK_DELAY := 4
## After a unit walks toward its target, it waits 300 ms before it walks again.
const FOLLOW_WAIT_FRAMES := 9
const DEAD_UNIT_FRAMES := 120  ## A dead unit stays on the map for 4 seconds.
const CRITICAL_PERCENT := 10.0
const CRITICAL_MULTIPLIER := 1.5
const DAMAGE_VARIANCE := 8.0  ## The damage is the attack plus a random value from -4 to 4.
## Units of an element do 1.35 times the damage to units of the element that they beat.
const ELEMENT_MULTIPLIER := 1.35
const ELEMENT_BEATS := {92: 93, 93: 95, 94: 92, 95: 96, 96: 94}
const SIEGE_DAMAGE_DONE := 0.5  ## Siege units do half the damage to units...
const SIEGE_DAMAGE_TAKEN := 1.25  ## ...and take more damage from units.
const HELP_RINGS := 4  ## An attacked item calls the units of its side within 4 tiles.
const FREE_TILE_RINGS := 5
## Target choice: the client prefers units, then the town hall, then
## buildings that produce, then buildings that attack. It ignores other items.
const SCORE_BASE := 1000
const SCORE_UNIT := 150
const SCORE_TOWN_HALL := 100
const SCORE_PRODUCER := 75
const SCORE_ATTACKER := 50
const NO_ATTACK_PENALTY := 10  ## Squared tiles added to the distance of items without attack.

const SUBCAT_TOWN_HALL := 135
const SUBCAT_TOWER := 211
const SUBCAT_FARM := 122
const SUBCAT_HEALING := 137
const SUBCAT_CLERIC := 72
const SUBCAT_SIEGE := 81
const RESOURCE_SUBCATS: Array[int] = [125, 126, 127]  ## Trees, stone and gold.
const CATEGORY_TERRAIN := 6
## Towers, castles, dragon killers and town halls shoot, except Town Hall I.
const SHOOTING_SUBCATS: Array[int] = [211, 231, 1711, 135]
const TOWN_HALL_I := 26
const ICE_TOWER := 384  ## Shoots only at units.
## A tower with towers on all 8 sides does not look for targets when the map
## has at least this number of towers.
const SURROUNDED_TOWER_COUNT := 100
## Units with a range of more than 1 that still fight at close range: the golem
## and yeti bosses, the juggernaut and the angel mecha.
const CLOSE_FIGHTERS: Array[int] = [538, 545, 650, 702]
## Units that keep a unit of their own side as target: healers and the engineer.
const SUPPORT_UNITS: Array[int] = [502, 570, 590, 866, 886]

const FRAMES_PER_SECOND := 30
const SUBCAT_BOSS := 84
## The domes (DomeManager of the client): a Protection Dome halves the damage
## to the items of its side whose tile is within its range; a Tower Enhancer
## halves the attack interval of the towers of its side that come on the map
## after it within its range, until it leaves the map.
const SUBCAT_DOMES := 1511
const PROTECTION_DOMES: Array[int] = [1357, 1358]
const TOWER_ENHANCER_DOME := 1359
## A stunned unit jumps for 1 second and stays down for 1.5 seconds.
const STUN_FRAMES := 75
const STUN_POPULATION_LIMIT := 4  ## Only units with less population can be stunned.
const POISON_TICK_FRAMES := 90  ## Poison hurts every 3 seconds.
const SWALLOW_FRAMES := 15  ## A swallowed item shrinks for 0.5 seconds, then dies.
const SWALLOW_MAX_LIFE := 500
const ENLARGED_ATTACK := 1.5
const BUFF_ATTACK := 1.5  ## See BattleFighter.wolf_buff.
const EXPLOSION_DAMAGE := 500
const KAMIKAZES: Array[int] = [575]  ## The kamikazes that explode in a chain.

var rng: RandomNumberGenerator
var frame := 0
## The level of the player. The client gives some bosses more life at higher levels, see BossAI.
var player_level := 1
## The configuration, for the units that abilities bring; can be null.
var config: GameConfig
## The battle is in the village of the player (normal mode of the client).
var in_own_village := false
## The casts of each spell of the player (spell id -> casts) and how the
## spell graphics play (see BattleSpell.read_graphics()), for the units that
## cast spells of the spell book, see cast_unit_spell().
var spell_uses := {}
var spell_graphics := {}
var fighters: Array[BattleFighter] = []  ## In the order in which they act in each frame.
var projectiles: Array[BattleProjectile] = []
var _removed: Array[BattleFighter] = []  # Items that left the map; others can still target them.
var _tiles := {}  # Vector2i -> BattleFighter on the tile, like the tile array of the client.
var _blocked := {}  # Vector2i -> true for tiles that walking units go around.
var _water := {}  # Vector2i -> true for the water of a quest island, see add_water().
var _towers := 0
var _domes: Array[BattleFighter] = []  # In the order in which they came on the map.
var _enhanced := {}  # Tower Enhancer -> Array[BattleFighter]: the towers that it makes faster.
var _timers: Array[Array] = []  # [frame, Callable], in the order in which they were set.
var _shields := {}  # Shield id -> [Rect2i of the protected tiles, part of the damage that passes, team or null].
var _last_shield_id := 0


func _init(random: RandomNumberGenerator) -> void:
	rng = random


## Fighters refer to each other through their targets. The sim clears these
## references when it is freed, so that the fighters can be freed too. Methods
## of the sim cannot be called here, so this does not use release().
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for item in fighters + _removed:
			item.target = null
			item.targeted_by.clear()


## Clears the references that make cycles, so that the sim and its fighters can
## be freed when the battle is over. Fighters refer to each other through their
## targets, and the callables of abilities, AIs, timers and connections keep
## the sim and its fighters. The sim must not step after this; BattleView calls
## it when it is deleted.
func release() -> void:
	for item in fighters + _removed:
		item.target = null
		item.targeted_by.clear()
		item.ability = null
		item.ai = null
		item.forced_events.clear()
		item.forced_end = Callable()
	for shot in projectiles:
		shot.on_land = Callable()
	fighters.clear()
	_removed.clear()
	projectiles.clear()
	_tiles.clear()
	_domes.clear()
	_enhanced.clear()
	_timers.clear()
	_shields.clear()
	for sig in get_signal_list():
		for connection in get_signal_connection_list(sig.name):
			disconnect(sig.name, connection.callable)


## Adds an item of the map. tile is the anchor tile, as in a save.
func add_item(def: GameConfig.ItemDef, tile: Vector2i, team: BattleFighter.Team) -> BattleFighter:
	var item := BattleFighter.new()
	item.def = def
	item.team = team
	item.tile = tile
	item.position = IsoGrid.tile_to_map(tile)
	item.face_point = item.position
	item.health = def.life
	item.max_health = def.life
	item.attack = def.attack
	item.defense = def.defense
	item.attack_interval = def.attack_interval
	item.attack_range = def.attack_range
	item.speed = def.velocity
	item.flying = def.flying
	item.attack_delay = rng.randi_range(0, MAX_ATTACK_DELAY)
	item.ability = AbilityTable.create(def.id)
	if item.is_unit():
		item.ai = BattleAI.create(def)
		item.origin = tile
		item.next_point = item.position
		if not _tiles.has(tile):
			_tiles[tile] = item
	elif def.category_id != CATEGORY_TERRAIN:
		var area := item.footprint()
		for x in range(area.position.x, area.end.x):
			for y in range(area.position.y, area.end.y):
				_tiles[Vector2i(x, y)] = item
				if blocks_walks(def):
					_blocked[Vector2i(x, y)] = true
	if def.subcat_functional == SUBCAT_TOWER:
		_towers += 1
		var enhancer := dome_over(item, [TOWER_ENHANCER_DOME])
		if enhancer != null:
			item.attack_interval = floori(def.attack_interval / 2.0)
			_enhanced[enhancer].append(item)
	if def.subcat_functional == SUBCAT_DOMES:
		_domes.append(item)
		_enhanced[item] = [] as Array[BattleFighter]
	fighters.append(item)
	if item.is_unit():
		item.ai.on_added(self, item)
	item.added_frame = frame
	if item.ability != null:
		item.ability.on_added(self, item)
		item.ability.make_buttons(self, item)
	added.emit(item)
	return item


## Makes tiles water, as the water areas of a quest island: the client marks
## them as taken, so no unit stands on them and walking units go around them.
func add_water(tiles: Array[Vector2i]) -> void:
	for tile in tiles:
		_water[tile] = true
		_blocked[tile] = true


## Walking units go around the tiles of an item of this kind: all items except
## units, terrain and farms. Units do not block a path. The village walks
## (UnitOrders) use the same rule, because the client has one map engine for
## both.
static func blocks_walks(def: GameConfig.ItemDef) -> bool:
	return not def.is_unit() and def.category_id != CATEGORY_TERRAIN and def.subcat_functional != SUBCAT_FARM


## A tile on the map without an item and without water, as the client finds
## free tiles in its tile array.
func is_free(tile: Vector2i) -> bool:
	return _on_map(tile) and not _tiles.has(tile) and not _water.has(tile)


## Runs one frame.
func step() -> void:
	for timer: Array in _timers.filter(func(timer: Array) -> bool: return timer[0] <= frame):
		_timers.erase(timer)
		timer[1].call()
	for item: BattleFighter in fighters.duplicate():
		if item.dead and item.is_unit():
			item.remove_frames -= 1
			if item.remove_frames <= 0:
				_remove(item)
	_update_projectiles()
	for item: BattleFighter in fighters.duplicate():
		if item.dead:
			if item.is_unit():
				_update_unit(item)
			continue
		if item.forced_action >= 0:
			_update_forced(item)
		if item.ability != null and not item.dead:
			item.ability.on_update(self, item)
			if not item.ability.buttons.is_empty() and (frame - item.added_frame) % FRAMES_PER_SECOND == 0:
				item.ability.tick_buttons(self, item)
		if item.is_unit():
			_update_unit(item)
		elif not item.dead:
			_update_building(item)
	frame += 1


## The player clicks button id of the portrait of fighter, see
## BattleAbility.use_button(). Returns false when it cannot be used now.
func use_button(fighter: BattleFighter, id: int) -> bool:
	return fighter.ability != null and fighter.team == BattleFighter.Team.PLAYER and fighter.ability.use_button(self, fighter, id)


## An order of the player: the unit walks to tile and does not attack on the way.
func order_walk(unit: BattleFighter, tile: Vector2i) -> bool:
	if MOVE_SOUNDS.has(unit.def.id):
		sound_played.emit(MOVE_SOUNDS[unit.def.id], -1)
	unit.attacking = false
	set_target(unit, null)
	unit.ai.state = BattleAI.State.FORCED_MOVE
	return walk(unit, tile)


## An order to units of one side, as the client gives it when the player
## clicks tile (or a group AI orders its units, see CollectiveAI): the units
## walk to tile in a formation, see BattleFormation. They attack an item of the
## other side on tile, and they stand around an item of their side or a tree
## or deposit on tile.
func order(units: Array[BattleFighter], tile: Vector2i) -> void:
	var living: Array[BattleFighter] = units.filter(func(unit: BattleFighter) -> bool: return not unit.dead)
	if living.is_empty():
		return
	var opponent := _opponent(living[0].team)
	var item: BattleFighter = _tiles.get(tile)
	var stands := {}
	if item != null and (item.team == opponent or item.def.subcat_functional in RESOURCE_SUBCATS):
		var can_stand := func(candidate: Vector2i) -> bool: return _is_standable(candidate) or _tiles.get(candidate) in living
		stands = BattleFormation.attack_tiles(item, living, can_stand)
	else:
		var tiles := BattleFormation.spiral_tiles(item.tile, living.size(), is_free) if item != null \
				else BattleFormation.square_tiles(tile, living.size(), is_free)
		for i in tiles.size():
			stands[living[i]] = tiles[i]
	for unit: BattleFighter in stands:
		if item != null and item.team == opponent:
			unit.ai.state = BattleAI.State.FORCED_MOVE
			unit.attacking = true
			set_target(unit, item)
			if not walk(unit, stands[unit]):
				set_target(unit, null)
		else:
			order_walk(unit, stands[unit])


## Opens a door in a wall: units can walk through it.
func open_door(door: BattleFighter) -> void:
	var area := door.footprint()
	for x in range(area.position.x, area.end.x):
		for y in range(area.position.y, area.end.y):
			_blocked.erase(Vector2i(x, y))
	door.opened = true
	state_changed.emit(door)


## The first dome with one of ids on the side of item whose range covers the
## tile of item (DomeManager.isInDomeRange of the client), or null. A dome
## covers the square of the tiles within its range - 1 of its tile.
func dome_over(item: BattleFighter, ids: Array[int]) -> BattleFighter:
	if item.dead:
		return null
	for dome in _domes:
		var reach := dome.attack_range - 1
		if dome.def.id in ids and dome.team == item.team and absi(item.tile.x - dome.tile.x) <= reach and absi(item.tile.y - dome.tile.y) <= reach:
			return dome
	return null


## Takes an item off the map, for example a treasure that the player collects.
func remove_item(item: BattleFighter) -> void:
	_remove(item)


## The item on tile, as the tile array of the client has it, or null.
func fighter_at(tile: Vector2i) -> BattleFighter:
	return _tiles.get(tile)


## The unit attacks target; it walks next to it when it is out of range.
func attack(unit: BattleFighter, target: BattleFighter) -> void:
	if unit.dead or unit.incapacitated:
		return
	unit.attacking = true
	set_target(unit, target)
	if distance(unit, target) <= unit.attack_range:
		return
	var stand: Variant = _formation_tile(target, unit)
	if stand != null and not walk(unit, stand):
		set_target(unit, null)


## The unit walks to tile. Returns false when it cannot get there.
func walk(unit: BattleFighter, tile: Vector2i) -> bool:
	if unit.dead or unit.incapacitated:
		return false
	if unit.ability != null and unit.ability.teleports:
		if unit.forced_action < 0 and frame >= unit.ability.teleport_ready:
			unit.ability.teleport_message_shown = false
			_teleport(unit, tile)
			return true
		# IsoSpecialUnit.setMove: once until the next teleport, then the unit walks.
		if frame < unit.ability.teleport_ready and not unit.ability.teleport_message_shown:
			unit.ability.teleport_message_shown = true
			show_numbers(unit, [[NumberParticle.TEXT_RED, "Teleport not ready yet"]])
	var nodes: Array[Vector2i] = []
	if unit.flying:
		nodes = _line(unit.tile, tile)
		if nodes.is_empty():
			return false
		nodes.append(tile)
	else:
		nodes = Pathfinder.find_route(unit.tile, tile, _is_walkable)
		if nodes.size() == 1:
			nodes.append(tile)  # The client walks to the goal twice when it is the first step.
	if nodes.is_empty():
		return false
	unit.walk_point = IsoGrid.tile_to_map(nodes.pop_front())
	unit.path = nodes
	if unit.ability != null:
		unit.ability.on_start_move(self, unit)
	return true


func set_target(item: BattleFighter, target: BattleFighter) -> void:
	if item.target == target:
		return
	if item.target != null:
		item.target.targeted_by.erase(item)
	item.target = target
	if target != null:
		target.targeted_by.append(item)


## The distance in tiles between the nearest tiles of two items, counting a
## diagonal step as one.
func distance(a: BattleFighter, b: BattleFighter) -> int:
	var area_a := a.footprint()
	var area_b := b.footprint()
	var gap_x := maxi(maxi(area_b.position.x - area_a.end.x + 1, area_a.position.x - area_b.end.x + 1), 0)
	var gap_y := maxi(maxi(area_b.position.y - area_a.end.y + 1, area_a.position.y - area_b.end.y + 1), 0)
	return maxi(gap_x, gap_y)


## The enemy that the client chooses for item from tile, within range tiles.
func nearest_enemy(item: BattleFighter, tile: Vector2i, range_tiles: int) -> BattleFighter:
	return nearest_target(item, tile, range_tiles, func(other: BattleFighter) -> bool: return true, false)


## The best target for item near tile that passes filter: on the side of item
## when own_side, else on the other side. See SCORE_BASE for the order.
func nearest_target(item: BattleFighter, tile: Vector2i, range_tiles: int, filter: Callable, own_team: bool) -> BattleFighter:
	var team := item.team if own_team else _opponent(item.team)
	var best: BattleFighter = null
	var best_score := -1
	for other in fighters:
		if other.team != team or other.dead:
			continue
		var offset := other.tile - tile
		var squared := offset.x * offset.x + offset.y * offset.y
		var score := _target_score(other, squared)
		if score > best_score and squared <= range_tiles * range_tiles and other.tile != tile and filter.call(other):
			best = other
			best_score = score
	return best


## Up to count units on the side of item within range tiles of it that pass
## filter, nearest first. The unit itself is not included.
func nearest_units(item: BattleFighter, range_tiles: int, count: int, filter: Callable) -> Array[BattleFighter]:
	var found: Array[BattleFighter] = []
	var squares := {}
	for other in fighters:
		var offset := other.tile - item.tile
		var squared := offset.x * offset.x + offset.y * offset.y
		if other.team == item.team and other.is_unit() and squared <= range_tiles * range_tiles and other.tile != item.tile and filter.call(other):
			found.append(other)
			squares[other] = squared
	found.sort_custom(func(a: BattleFighter, b: BattleFighter) -> bool: return squares[a] < squares[b])
	return found.slice(0, count)


func needs_healing(unit: BattleFighter) -> bool:
	return unit.is_unit() and not unit.dead and unit.health < unit.max_life() and unit.def.subcat_functional != SUBCAT_SIEGE


func is_wounded_siege(unit: BattleFighter) -> bool:
	return unit.is_unit() and not unit.dead and unit.health < unit.max_life() and unit.def.subcat_functional == SUBCAT_SIEGE


## healer: the fighter that heals, or null.
func heal(target: BattleFighter, amount: int, healer: BattleFighter = null) -> void:
	if target.dead:
		return
	target.health = mini(target.health + amount, target.max_life())
	healed.emit(target, amount)
	if _may_show_number(target):
		show_numbers(target, [[NumberParticle.HEAL, amount]])
	if healer != null and healer.ability != null:
		healer.ability.add_limit(self, healer, amount, true)
		healer.ability.on_healing_done(self, healer, amount)


## Shows values over the item as floating numbers, see numbers_shown. The
## client keeps a number with a life of 0 frames, which never shows; the port
## does not show it.
func show_numbers(fighter: BattleFighter, values: Array, scale_factor := 1.0, life := NumberParticle.LIFE, shift := Vector2.ZERO) -> void:
	if life > 0:
		numbers_shown.emit(fighter, values, scale_factor, life, shift)


## Whether the number of a hit or a heal of the item shows: at most one in
## NUMBER_INTERVAL frames.
func _may_show_number(item: BattleFighter) -> bool:
	if frame - item.number_frame < NUMBER_INTERVAL:
		return false
	item.number_frame = frame
	return true


## An attack of amount points on target. attacker can be null.
func receive_attack(target: BattleFighter, amount: int, attacker: BattleFighter) -> void:
	if amount == 0 or target.dead or target.untouchable:
		return
	if dome_over(target, PROTECTION_DOMES) != null:
		amount = floori(amount / 2.0)
		if amount == 0:
			return
	if target.ability != null and not target.ability.on_attacked(self, target, amount, attacker):
		return
	var points := float(amount)
	if attacker != null and attacker.enlarged:
		points *= ENLARGED_ATTACK
	if attacker != null and attacker.wolf_buff:
		points *= BUFF_ATTACK
	if attacker != null and attacker.attack_adder_buff:
		points *= BUFF_ATTACK
	if attacker != null and attacker.is_unit() and target.is_unit():
		if attacker.def.subcat_functional == SUBCAT_SIEGE:
			points = ceilf(points * SIEGE_DAMAGE_DONE)
		if target.def.subcat_functional == SUBCAT_SIEGE:
			points = ceilf(points * SIEGE_DAMAGE_TAKEN)
	var critical := rng.randf() * 100 < CRITICAL_PERCENT
	var variance := rng.randf() * DAMAGE_VARIANCE - DAMAGE_VARIANCE / 2
	points = (points + absf(variance)) * CRITICAL_MULTIPLIER if critical else points + variance
	var absorbed := floorf(points - points * shield_factor(target.tile, target.team) + 0.5)
	points -= absorbed
	points *= target.damage_factor
	var damage := maxi(floori(points - target.defense + 0.5), 1)
	target.health -= damage
	if target.cannot_die:
		target.health = maxi(target.health, 1)
	hit.emit(target, attacker, damage, critical)
	if _may_show_number(target):
		var kind := NumberParticle.DAMAGE_ENEMY if target.team == BattleFighter.Team.ENEMY else NumberParticle.DAMAGE_SELF
		show_numbers(target, [[kind, damage], [NumberParticle.ABSORBED, int(absorbed)]], CRITICAL_NUMBER_SCALE if critical else 1.0)
	if attacker != null and attacker.ability != null:
		attacker.ability.add_limit(self, attacker, damage, false)
		attacker.ability.on_damage_done(self, attacker, damage)
	if target.health <= 0:
		target.health = 0
		_kill(target, attacker)
		return
	if attacker == null:
		return
	if target.is_unit():
		target.ai.on_attacked(self, target, attacker, damage)
	elif target.attack > 0 and (target.target == null or target.target.attack == 0):
		set_target(target, attacker)
	_call_for_help(target, attacker)


## Runs action after this number of frames, at the start of a frame. The
## client times states in milliseconds with timers that run beside the frames;
## the port counts them in frames at 30 frames per second.
func after(frames: int, action: Callable) -> void:
	_timers.append([frame + frames, action])


## Up to count items of team within radius tiles of tile that pass filter,
## nearest first, as the client finds units and buildings for spells and
## abilities. The distance is measured to the anchor tile of an item. Without
## with_centre, an item on tile is not included.
func items_near(tile: Vector2i, radius: int, count: int, team: BattleFighter.Team, with_centre: bool, filter: Callable) -> Array[BattleFighter]:
	var found: Array[BattleFighter] = []
	var squares := {}
	for item in fighters:
		var offset := item.tile - tile
		var squared := offset.x * offset.x + offset.y * offset.y
		if item.team == team and squared <= radius * radius and (with_centre or item.tile != tile) and filter.call(item):
			found.append(item)
			squares[item] = squared
	# The order of the items is the order in which they came on the map; the
	# sort keeps it among items at the same distance.
	var order := {}
	for i in found.size():
		order[found[i]] = i
	found.sort_custom(func(a: BattleFighter, b: BattleFighter) -> bool: return squares[a] < squares[b] or (squares[a] == squares[b] and order[a] < order[b]))
	return found.slice(0, count)


## Kills item, for example a unit that a spell swallowed. killer can be null.
func kill(item: BattleFighter, killer: BattleFighter = null) -> void:
	if not item.dead:
		item.health = 0
		_kill(item, killer)


## The unit cannot walk or attack for STUN_FRAMES. Bosses, enlarged units,
## units that are already stunned or frozen, and units with population_limit
## or more population are not stunned.
func stun(unit: BattleFighter, population_limit: int = STUN_POPULATION_LIMIT) -> void:
	if not unit.is_unit() or unit.dead or unit.enlarged or unit.incapacitated or unit.def.subcat_functional == SUBCAT_BOSS or unit.def.population >= population_limit:
		return
	if unit.ability != null and unit.ability.immune_to_stun:
		return
	unit.incapacitated = true
	unit.stunned = true
	unit.animation = BattleFighter.Pose.DYING
	state_changed.emit(unit)
	after(STUN_FRAMES, func() -> void:
		unit.stunned = false
		_end_incapacity(unit))


## The unit stops and cannot walk or attack for the number of frames. The
## client uses one state for stunned and frozen units: a stun that ends during a
## freeze also ends the freeze, and the same is true the other way round.
func freeze(unit: BattleFighter, frames: int) -> void:
	if not unit.is_unit() or unit.dead or (unit.ability != null and unit.ability.immune_to_freeze):
		return
	unit.walk_point = null
	unit.path.clear()
	unit.moving = false
	unit.incapacitated = true
	unit.frozen = true
	state_changed.emit(unit)
	after(frames, func() -> void:
		unit.frozen = false
		_end_incapacity(unit))


## The unit is frozen for ticks * interval frames and takes damage points (an
## attack of attacker) every interval frames (freeze of the client units).
func freeze_with_damage(unit: BattleFighter, attacker: BattleFighter, damage: int, ticks: int, interval: int) -> void:
	if not unit.is_unit() or unit.dead or unit.frozen or (unit.ability != null and unit.ability.immune_to_freeze):
		return
	freeze(unit, ticks * interval)
	if damage > 0:
		for i in ticks:
			after(interval * (i + 1), func() -> void:
				if not unit.dead:
					receive_attack(unit, damage, attacker if attacker in fighters else null))


## Electricity holds the unit for ticks * interval frames: it cannot act, and
## takes damage points (an attack of attacker) every interval frames
## (electrocute of the client). It keeps its target.
func electrocute(unit: BattleFighter, attacker: BattleFighter, damage: int, ticks: int, interval: int) -> void:
	if not unit.is_unit() or unit.dead or unit.electrocuted or (unit.ability != null and unit.ability.immune_to_electricity):
		return
	unit.electrocuted = true
	unit.incapacitated = true
	state_changed.emit(unit)
	for i in ticks:
		after(interval * (i + 1), func() -> void:
			if damage > 0 and not unit.dead:
				receive_attack(unit, damage, attacker if attacker in fighters else null)
			if i == ticks - 1:
				unit.electrocuted = false
				unit.incapacitated = unit.frozen or unit.stunned or unit.in_air
				state_changed.emit(unit))


## The unit loses damage points (an attack, see receive_attack()) every
## POISON_TICK_FRAMES, ticks times. At each tick it can pass the poison to the
## nearest units within 1 tile on the side that attacker attacks: up to
## infects units, the poisoned unit included, so it passes the poison to
## infects - 1 others. They get ticks - 1 ticks of the first poison, also when
## they get it later. Without ticks the client's timer does not stop: such a
## unit stays poisoned until it dies.
func poison(unit: BattleFighter, damage: int, ticks: int, infects: int, attacker: BattleFighter) -> void:
	if not unit.is_unit() or unit.dead or unit.poisoned or (unit.ability != null and unit.ability.immune_to_poison):
		return
	unit.poisoned = true
	state_changed.emit(unit)
	_poison_tick(unit, damage, ticks, infects, attacker, ticks)


## A kamikaze explodes (explode of the client): it takes EXPLOSION_DAMAGE,
## and each item on the 5 x 5 tiles around it takes EXPLOSION_DAMAGE, whatever
## its side. Other kamikazes there explode after up to half a second instead;
## units not in the row or the column of the kamikaze fly 4 tiles away.
func explode(unit: BattleFighter) -> void:
	receive_attack(unit, EXPLOSION_DAMAGE, unit)
	sound_played.emit(SoundEffect.ATTACK_CANNON, -1)
	var done := {}
	for dy in range(-2, 3):
		for dx in range(-2, 3):
			var item: BattleFighter = _tiles.get(unit.tile + Vector2i(dx, dy))
			if item == null or item.dead or done.has(item) or item == unit:
				continue
			done[item] = true
			if item.def.id in KAMIKAZES:
				after(rng.randi_range(0, FRAMES_PER_SECOND / 2), func() -> void:
					if not item.dead:
						explode(item))
			elif item.is_unit():
				if dx != 0 and dy != 0:
					push_in_air(item, unit, 4)
				receive_attack(item, EXPLOSION_DAMAGE, unit)
			else:
				receive_attack(item, EXPLOSION_DAMAGE, unit)


## The unit joins team, as a monk converts it: it drops its target, and the
## units that attack it drop it. It fights for its new side.
func convert(unit: BattleFighter, team: BattleFighter.Team) -> void:
	if unit.dead or unit.team == team:
		return
	converted.emit(unit, team)
	set_target(unit, null)
	unit.attacking = false
	for other in unit.targeted_by.duplicate():
		set_target(other, null)
	unit.team = team
	unit.converted = not unit.converted
	unit.ai.state = BattleAI.State.IDLE
	unit.ai.condition = BattleAI.Condition.AGGRESSIVE
	state_changed.emit(unit)


## The unit burns: it takes damage points (an attack of attacker) every
## interval frames, ticks times (incinerate of the client). A burning unit
## does not get the state again.
func incinerate(unit: BattleFighter, attacker: BattleFighter, damage: int, ticks: int, interval: int) -> void:
	if not unit.is_unit() or unit.dead or unit.burning or (unit.ability != null and unit.ability.immune_to_burn):
		return
	unit.burning = true
	state_changed.emit(unit)
	for i in ticks:
		after(interval * (i + 1), func() -> void:
			if not unit.dead:
				receive_attack(unit, damage, attacker if attacker in fighters else null)
			if i == ticks - 1:
				unit.burning = false
				state_changed.emit(unit))


## The unit does ENLARGED_ATTACK times its damage for the number of frames,
## and cannot be stunned. An enlarged unit does not get the state again.
func enlarge(unit: BattleFighter, frames: int) -> void:
	if not unit.is_unit() or unit.dead or unit.enlarged:
		return
	unit.enlarged = true
	state_changed.emit(unit)
	after(frames, func() -> void:
		unit.enlarged = false
		state_changed.emit(unit))


## The item shrinks into a hole and dies after SWALLOW_FRAMES, unless it is a
## unit with SWALLOW_MAX_LIFE or more life.
func swallow(item: BattleFighter) -> void:
	if item.dead or item.swallowed or not item.can_be_swallowed() or (item.ability != null and item.ability.immune_to_swallow):
		return
	item.swallowed = true
	state_changed.emit(item)
	after(SWALLOW_FRAMES, kill.bind(item))


## A unit that a spell or an ability brings, with this life.
func summon(def: GameConfig.ItemDef, tile: Vector2i, team: BattleFighter.Team, life: int) -> BattleFighter:
	var unit := add_item(def, tile, team)
	unit.summoned = true
	unit.health = life
	unit.max_health = life
	return unit


## Protects the square of area tiles with corner as its tile of largest x and
## y: an item of team on these tiles takes only factor of the damage. Without
## a team the shield protects the items of all sides, as in the client.
## Returns the id for remove_shield(). With an area of 0 the shield protects
## no tile.
func add_shield(corner: Vector2i, area: int, factor: float, team: Variant = null) -> int:
	_last_shield_id += 1
	_shields[_last_shield_id] = [Rect2i(corner - Vector2i(area - 1, area - 1), Vector2i(area, area)), factor, team]
	return _last_shield_id


func remove_shield(shield_id: int) -> void:
	_shields.erase(shield_id)


## The part of the damage that passes to an item of team on tile: the factor
## of the first shield that protects it, or 1. Shields do not add up.
func shield_factor(tile: Vector2i, team: BattleFighter.Team = BattleFighter.Team.NEUTRAL) -> float:
	for shield: Array in _shields.values():
		if shield[0].has_point(tile) and (shield[2] == null or shield[2] == team):
			return shield[1]
	return 1.0


## The unit walks this number of pixels per frame, until a change or the end
## of the battle. The client keeps the new speed when the unit dies.
func set_speed(unit: BattleFighter, speed: int) -> void:
	unit.speed = speed
	state_changed.emit(unit)


func set_attack_range(item: BattleFighter, tiles: int) -> void:
	item.attack_range = tiles
	state_changed.emit(item)


## The unit flies through the air, away from source, and lands distance tiles
## farther on the free tile nearest to that point (pushInAir of the client). It
## cannot act for frames frames. Bosses, enlarged units, units that cannot act
## and units whose ability protects them do not move.
func push_in_air(unit: BattleFighter, source: BattleFighter, distance: int, frames := FRAMES_PER_SECOND) -> void:
	if not unit.is_unit() or unit.dead or unit.enlarged or unit.incapacitated or unit.in_air or unit.def.subcat_functional == SUBCAT_BOSS:
		return
	if unit.ability != null and unit.ability.immune_to_push:
		return
	var direction := Vector2(unit.tile - source.tile)
	direction = direction.normalized() if direction != Vector2.ZERO else Vector2(rng.randf(), rng.randf()).normalized()
	var goal := Vector2i((Vector2(unit.tile) + direction * distance).round()).clamp(Vector2i.ZERO, Vector2i.ONE * (IsoGrid.MAP_TILES - 1))
	var landing: Variant = BattleFormation.nearest_free_tile(goal, IsoGrid.MAP_TILES, is_free)
	if landing == null or _water.has(landing):
		return
	unit.incapacitated = true
	unit.in_air = true
	unit.walk_point = null
	unit.path.clear()
	unit.moving = false
	if _tiles.get(unit.tile) == unit:
		_tiles.erase(unit.tile)
	unit.tile = landing
	_tiles[landing] = unit
	pushed.emit(unit, frames)
	after(frames, func() -> void:
		unit.in_air = false
		unit.position = IsoGrid.tile_to_map(unit.tile)
		unit.next_point = unit.position
		unit.incapacitated = unit.frozen or unit.stunned
		if not unit.dead:
			unit.ai.on_arrived(self, unit)
		state_changed.emit(unit))


## Teleport of the client (enableTeleport): the unit plays its first special
## animation, then after 0.25 seconds it is on the free tile nearest to
## tile and plays its second special animation. It can teleport again 3
## seconds later.
func _teleport(unit: BattleFighter, tile: Vector2i) -> void:
	unit.ability.teleport_ready = frame + 1000000
	var first := UnitSprite.Action.SPECIAL
	play_special(unit, first, animation_frames(unit, first, 20), {}, func() -> void:
		after(roundi(0.25 * FRAMES_PER_SECOND), func() -> void:
			if unit.dead:
				return
			var landing: Variant = BattleFormation.nearest_free_tile(tile, IsoGrid.MAP_TILES, is_free)
			if landing != null and not _water.has(landing):
				if _tiles.get(unit.tile) == unit:
					_tiles.erase(unit.tile)
				unit.tile = landing
				_tiles[landing] = unit
				unit.position = IsoGrid.tile_to_map(landing)
				unit.next_point = unit.position
				unit.walk_point = null
				unit.path.clear()
				unit.moving = false
			# The move ends here: an ordered move gives the unit back to its AI.
			if unit.ai != null:
				unit.ai.on_arrived(self, unit)
			play_special(unit, first + 1, animation_frames(unit, first + 1, 20), {}, func() -> void:
				unit.ability.teleport_ready = frame + 3 * FRAMES_PER_SECOND, true)), true)


## The unit flies half the way to source in one second, then flies tiles away
## from it (absorbAndPush). Bosses, giants and units that cannot act stay.
func absorb_and_push(unit: BattleFighter, source: BattleFighter, tiles: int) -> void:
	if not unit.is_unit() or unit.dead or unit.incapacitated or unit.def.subcat_functional == SUBCAT_BOSS:
		return
	if unit.ability != null and (unit.ability.immune_to_push or unit.ability.giant):
		return
	push_in_air(unit, source, -maxi(distance(unit, source) / 2, 1))
	after(FRAMES_PER_SECOND, func() -> void: push_in_air(unit, source, tiles))


## A magic particle of the client on tile: after delay frames and then the
## attack frame of its type, it attacks the item of the other side on the tile
## with value points (MagicParticle). action, when given, replaces the attack:
## it gets the attacker, the item on the tile (or null) and the value.
func particle(attacker: BattleFighter, tile: Vector2i, type: int, value: int, delay: int, action := Callable(), hits_empty := false) -> void:
	particle_added.emit(type, tile, delay)
	var attack_frame: int = MagicParticles.attack_frame(type)
	if attack_frame < 0:
		return
	after(delay + attack_frame, func() -> void:
		var side := BattleFighter.Team.PLAYER if attacker == null or attacker.team == BattleFighter.Team.ENEMY else BattleFighter.Team.ENEMY
		var targets := items_near(tile, 0, 1, side, true, func(item: BattleFighter) -> bool: return not item.dead and item.is_valid_target())
		var target: BattleFighter = targets[0] if not targets.is_empty() else null
		if target == null and not hits_empty:
			return
		if action.is_valid():
			action.call(attacker, target, value)
		elif target != null:
			receive_attack(target, value, attacker if attacker == null or not attacker.dead or attacker in fighters else null))


## The units of the other side within max_range tiles of unit are pushed
## push_tiles away and take the attack of unit times multiplier
## (doWhirlwind). A unit without a target takes the first of them as target.
func whirlwind(unit: BattleFighter, multiplier := 0.45, push_tiles := 1, max_range := 3) -> void:
	for enemy in items_near(unit.tile, max_range, 20, _opponent(unit.team), true, func(item: BattleFighter) -> bool: return item.is_unit() and not item.dead):
		if enemy.dead:
			continue
		push_in_air(enemy, unit, push_tiles)
		receive_attack(enemy, int(unit.attack * multiplier), unit)
		if unit.target == null and not enemy.dead:
			set_target(unit, enemy)


## The fighter plays the animation action (UnitSprite.Action) for frames
## frames. At frame n of the animation (from 1, as the frames of a Flash clip),
## events[n] runs. At the end, on_end runs. While it plays, the ability is
## busy, and with incapacitate the fighter cannot walk or attack.
func play_special(fighter: BattleFighter, action: int, frames: int, events := {}, on_end := Callable(), incapacitate := false) -> void:
	fighter.forced_action = action
	fighter.forced_frames = frames
	fighter.forced_frame = 0
	fighter.forced_events = events
	fighter.forced_end = on_end
	fighter.walk_point = null
	fighter.path.clear()
	fighter.moving = false
	if incapacitate:
		fighter.incapacitated = true
	if fighter.ability != null:
		fighter.ability.busy = true
	state_changed.emit(fighter)


## Ends the special animation of the fighter at once, without its end action.
func stop_special(fighter: BattleFighter) -> void:
	if fighter.forced_action < 0:
		return
	fighter.forced_action = -1
	fighter.forced_events = {}
	fighter.forced_end = Callable()
	fighter.incapacitated = fighter.frozen or fighter.stunned or fighter.in_air
	if fighter.ability != null:
		fighter.ability.busy = false
	state_changed.emit(fighter)


## The number of frames of the animation action (UnitSprite.Action) of the
## graphic of the fighter, or fallback when the battle has no graphics.
func animation_frames(fighter: BattleFighter, action: int, fallback: int) -> int:
	if fighter.graphic == null:
		return fallback
	var frames := fighter.graphic.clip_frames(action)
	return frames if frames > 0 else fallback


## A unit that an ability brings on the free tile nearest to near, on team.
## Summoned units do not count in quests.
func spawn(def: GameConfig.ItemDef, near: Vector2i, team: BattleFighter.Team, summoned := true, rings := IsoGrid.MAP_TILES) -> BattleFighter:
	if def == null:
		return null
	var tile: Variant = BattleFormation.nearest_free_tile(near, rings, is_free)
	if tile == null:
		return null
	var unit := add_item(def, tile, team)
	unit.summoned = summoned
	return unit


## A shot of shooter at target with its own graphic, which hurts target by
## damage when it lands, or does nothing when damage is negative. on_land runs
## when it lands. Returns the shot.
func shoot(shooter: BattleFighter, target: BattleFighter, graphic: String, damage: int, on_land := Callable(), from: Variant = null) -> BattleProjectile:
	var shot := BattleProjectile.fire(shooter, target, rng, graphic, from)
	shot.damage = damage
	shot.on_land = on_land
	projectiles.append(shot)
	shot_fired.emit(shot)
	return shot


## A shot of shooter with its own graphic that flies to tile and hurts
## nobody; on_land runs when it lands, with the shot.
func shoot_at(shooter: BattleFighter, tile: Vector2i, graphic: String, on_land: Callable) -> BattleProjectile:
	var shot := BattleProjectile.fire_at(shooter, IsoGrid.tile_to_map(tile), graphic)
	shot.on_land = on_land
	projectiles.append(shot)
	shot_fired.emit(shot)
	return shot


## A beam of shooter with its own graphic to target, or to tile when target
## is null, that lasts frames frames. It hurts target by damage when it ends,
## or nobody when damage is negative. on_land runs when it ends, with the shot.
func shoot_beam(shooter: BattleFighter, target: BattleFighter, tile: Vector2i, graphic: String, frames: int, damage := -1, on_land := Callable()) -> BattleProjectile:
	var shot := BattleProjectile.beam_to(shooter, target, IsoGrid.tile_to_map(tile), graphic, frames)
	shot.damage = damage if target != null else -1
	shot.on_land = on_land
	projectiles.append(shot)
	shot_fired.emit(shot)
	return shot


## The unit shows the graphic of look, or its own graphic when look is null
## (setGraphic of the client, for the Chameleon).
func change_look(fighter: BattleFighter, look: GameConfig.ItemDef) -> void:
	fighter.look = look
	look_changed.emit(fighter)


## Plays the effect graphic once on tile. Only the view uses it.
func effect(graphic: String, tile: Vector2i) -> void:
	effect_played.emit(graphic, tile)


## A unit casts spell_id on tile with its own copy of the spell, at the level
## that the casts of the player give (MagicSpell.spellLevel of the client).
func cast_unit_spell(spell_id: int, tile: Vector2i) -> void:
	var spell := unit_spell(spell_id)
	if spell != null:
		spell.cast(self, tile, unit_spell_level(spell_id))


## The level of spell_id for the units that cast it: the level of the casts of the player.
func unit_spell_level(spell_id: int) -> int:
	return config.spell_level(spell_uses.get(spell_id, 0)) if config != null else 1


## A new copy of spell_id for a unit, or null when the port does not have it.
func unit_spell(spell_id: int) -> BattleSpell:
	var def := config.get_spell(spell_id) if config != null else null
	if def == null:
		return null
	var spell := BattleSpell.create(def, config, spell_graphics.get(def.img_name, {}))
	if spell != null:
		spell_created.emit(spell)
	return spell


## The item of the configuration, or null when the battle has no configuration.
func config_item(id: int) -> GameConfig.ItemDef:
	return config.get_item(id) if config != null else null


func _update_forced(fighter: BattleFighter) -> void:
	fighter.forced_frame += 1
	var event: Variant = fighter.forced_events.get(fighter.forced_frame)
	if event != null:
		event.call()
	fighter.forced_frames -= 1
	if fighter.forced_frames <= 0 and fighter.forced_action >= 0:
		var on_end := fighter.forced_end
		stop_special(fighter)
		if on_end.is_valid() and not fighter.dead:
			on_end.call()


func _poison_tick(unit: BattleFighter, damage: int, ticks: int, infects: int, attacker: BattleFighter, left: int) -> void:
	after(POISON_TICK_FRAMES, func() -> void:
		if unit.dead:
			unit.poisoned = false
			return
		receive_attack(unit, damage, attacker)
		# The client also passes the poison on when this tick kills the unit.
		if infects > 0:
			var side := BattleFighter.Team.PLAYER if attacker != null and attacker.team == BattleFighter.Team.ENEMY else BattleFighter.Team.ENEMY
			for other in items_near(unit.tile, 1, infects, side, true, func(item: BattleFighter) -> bool: return item.is_unit() and not item.dead):
				poison(other, damage, ticks - 1, infects, attacker)
		if left == 1:
			unit.poisoned = false
			state_changed.emit(unit)
		elif not unit.dead:
			_poison_tick(unit, damage, ticks, infects, attacker, left - 1))


## When a unit can act again, the client drops its target.
func _end_incapacity(unit: BattleFighter) -> void:
	unit.incapacitated = false
	if not unit.dead:
		set_target(unit, null)
	state_changed.emit(unit)


func _update_unit(unit: BattleFighter) -> void:
	if unit.dead:
		if frame % ANIMATION_FRAMES == 0:
			unit.animation = BattleFighter.Pose.DYING
		return
	if frame % BattleAI.UPDATE_INTERVAL == 0:
		_tidy(unit)
		unit.ai.update(self, unit)
	# The AI still runs, but a stunned or frozen unit refuses its orders.
	if unit.incapacitated:
		return
	if unit.attacking and (frame + unit.attack_delay) % ATTACK_CHECK_FRAMES == 0:
		_update_attack(unit)
	_update_walk(unit)
	if frame % ANIMATION_FRAMES == 0:
		_update_animation(unit)
	unit.reposition_frames = maxi(unit.reposition_frames - 1, 0)
	unit.reattack_frames = maxi(unit.reattack_frames - 1, 0)


## The regular check of the client: a unit drops a dead target, takes its tile,
## and walks off a tile that another item covers.
func _tidy(unit: BattleFighter) -> void:
	if unit.target != null:
		if unit.target.team != unit.team and unit.target.team != BattleFighter.Team.NEUTRAL:
			unit.attacking = true
		if unit.target.dead:
			set_target(unit, null)
	if unit.moving:
		return
	var here: BattleFighter = _tiles.get(unit.tile)
	if here == null:
		_tiles[unit.tile] = unit
	elif here != unit and here.def.subcat_functional != SUBCAT_FARM:
		# An enemy unit stays on a tile of the player.
		if unit.team == BattleFighter.Team.ENEMY and here.team == BattleFighter.Team.PLAYER:
			return
		var free: Variant = _random_free_tile_near(unit.tile)
		if free != null:
			unit.ai.state = BattleAI.State.FORCED_MOVE
			walk(unit, free)
	var centre := IsoGrid.tile_to_map(unit.tile)
	if unit.position != centre:
		unit.walk_point = centre


func _update_attack(unit: BattleFighter) -> void:
	var target := unit.target
	if target == null:
		unit.attacking = false
		return
	if target.team == unit.team and not unit.def.id in SUPPORT_UNITS:
		set_target(unit, null)
		unit.attacking = false
		return
	if target.dead:
		return
	# A ranged unit shoots while it walks; a melee unit attacks when it stands.
	var ready := unit.next_point == unit.position or (not unit.moving and unit.attack_range <= 1) or unit.attack_range >= 2
	if distance(unit, target) <= unit.attack_range and ready:
		unit.path.clear()
		if not _tiles.has(unit.tile):
			_tiles[unit.tile] = unit
		if unit.attack_interval <= 0 or (frame + unit.attack_delay) % unit.attack_interval != 0:
			return
		if not target.is_valid_target():
			return
		if unit.ability != null and (unit.ability.busy or not unit.ability.on_attack(self, unit)):
			return
		if unit.is_special() and unit.animation != BattleFighter.Pose.ATTACKING:
			return  # The special attacks of these units come with their abilities.
		if unit.def.subcat_functional == SUBCAT_CLERIC:
			return
		if unit.attack_range > 1 and not unit.def.id in CLOSE_FIGHTERS and not (unit.ability != null and unit.ability.ranged_melee):
			var delay := unit.ability.shot_delay if unit.ability != null else 0
			if delay > 0:
				after(delay, func() -> void:
					if not unit.dead and unit.target == target and not target.dead:
						_shoot(unit, target, BattleProjectile.STEPPED_SHOTS.has(unit.def.id)))
			else:
				_shoot(unit, target, BattleProjectile.STEPPED_SHOTS.has(unit.def.id))
		else:
			receive_attack(target, _attack_against(unit, target), unit)
		return
	if target.is_unit() and target.moving and unit.reposition_frames == 0:
		attack(unit, target)
		unit.reposition_frames = FOLLOW_WAIT_FRAMES
	if not unit.moving and unit.reattack_frames == 0:
		attack(unit, target)
		unit.reattack_frames = FOLLOW_WAIT_FRAMES


## The client moves a unit with IsoGrid.step_toward() in each frame, and stops
## for one frame at each tile of its path.
func _update_walk(unit: BattleFighter) -> void:
	if unit.walk_point == null or unit.speed <= 0:
		unit.moving = false
		return
	unit.moving = true
	if unit.walk_point != unit.previous_walk_point:
		unit.previous_walk_point = unit.walk_point
		unit.next_point = unit.walk_point
	elif unit.position == unit.next_point:
		if not unit.path.is_empty():
			var next_tile: Vector2i = unit.path.pop_front()
			unit.walk_point = IsoGrid.tile_to_map(next_tile)
			if not unit.flying and _blocked.has(next_tile):
				unit.walk_point = null
				unit.path.clear()
		else:
			unit.walk_point = null
			unit.moving = false
			unit.ai.on_arrived(self, unit)
	if unit.position == unit.next_point:
		return
	unit.position = IsoGrid.step_toward(unit.position, unit.next_point, unit.speed)
	var tile := IsoGrid.nearest_tile(unit.position)
	if tile != unit.tile:
		if _tiles.get(unit.tile) == unit:
			_tiles.erase(unit.tile)
		if not _tiles.has(tile):
			_tiles[tile] = unit
		unit.tile = tile
		unit.ai.on_enter_tile(self, unit)
		if unit.ability != null:
			unit.ability.on_enter_tile(self, unit)


func _update_animation(unit: BattleFighter) -> void:
	if unit.moving:
		unit.animation = BattleFighter.Pose.WALKING
		unit.face_point = unit.next_point
	elif unit.attacking and unit.target != null:
		if unit.is_special():
			_update_special_cycle(unit)
		else:
			unit.animation = BattleFighter.Pose.ATTACKING
		unit.face_point = unit.target.position
	else:
		unit.animation = BattleFighter.Pose.IDLE


func _update_special_cycle(unit: BattleFighter) -> void:
	var ability := unit.ability
	unit.special_frames += ANIMATION_FRAMES
	match unit.animation:
		BattleFighter.Pose.ATTACKING:
			if unit.special_frames > ability.special_intervals[unit.special_index]:
				unit.special_frames = 0
				unit.animation = BattleFighter.Pose.SPECIAL
		BattleFighter.Pose.SPECIAL:
			if unit.special_frames > ability.special_durations[unit.special_index]:
				unit.special_frames = 0
				unit.animation = BattleFighter.Pose.ATTACKING
				unit.special_index = (unit.special_index + 1) % ability.special_intervals.size()
		_:
			unit.animation = BattleFighter.Pose.ATTACKING


func _update_building(building: BattleFighter) -> void:
	var subcat := building.def.subcat_functional
	if building.attack_interval <= 0 or frame % building.attack_interval != 0:
		return
	if subcat == SUBCAT_HEALING:
		var wounded := nearest_target(building, building.tile, building.attack_range, needs_healing, true)
		if wounded != null:
			heal(wounded, building.attack)
		return
	if building.team == BattleFighter.Team.NEUTRAL or not subcat in SHOOTING_SUBCATS or building.def.id == TOWN_HALL_I:
		return
	# A tower keeps its target only within half its range.
	if building.target != null and distance(building, building.target) > building.attack_range / 2.0:
		set_target(building, null)
	if (building.target == null or building.target.dead) and not _is_surrounded_by_towers(building):
		set_target(building, nearest_enemy(building, building.tile, building.attack_range))
	if building.target == null:
		return
	if building.def.id == ICE_TOWER and not building.target.is_unit():
		return
	if building.ability != null and not building.ability.on_attack(self, building):
		return
	_shoot(building, building.target, BattleProjectile.STEPPED_SHOTS.has(building.def.id) and building.ability == null)


## stepped: the shot is one of BattleProjectile.STEPPED_SHOTS, which the client
## does not fire at a target out of range.
func _shoot(shooter: BattleFighter, target: BattleFighter, stepped: bool) -> void:
	if stepped and distance(shooter, target) > shooter.attack_range:
		return
	var shot := BattleProjectile.fire(shooter, target, rng)
	projectiles.append(shot)
	shot_fired.emit(shot)


func _update_projectiles() -> void:
	for shot: BattleProjectile in projectiles.duplicate():
		shot.frames_left -= 1
		if shot.frames_left > 0:
			continue
		projectiles.erase(shot)
		shot_landed.emit(shot)
		if shot.attacker.ability != null:
			shot.attacker.ability.on_shot_landed(self, shot.attacker, shot)
		if shot.on_land.is_valid():
			shot.on_land.call(shot)
		var target := shot.target
		if shot.damage < 0:
			continue  # A shot that only carries an effect, see shoot().
		if shot.kind == BattleProjectile.Kind.STEPPED:
			# The client uses the attack of the shooter when the shot lands.
			if not target.dead and shot.attacker in fighters and shot.end.distance_to(BattleProjectile.stepped_aim(target, shot.definition["aim"])) <= BattleProjectile.HIT_RADIUS:
				receive_attack(target, _attack_against(shot.attacker, target), shot.attacker)
		elif _pixel_distance(shot.aim, target) <= BattleProjectile.HIT_RADIUS:
			receive_attack(target, shot.damage, shot.attacker)
			if shot.attacker.is_unit():
				shot.attacker.ai.on_shot_hit(self, shot.attacker, target)


func _attack_against(attacker: BattleFighter, target: BattleFighter) -> int:
	if ELEMENT_BEATS.get(attacker.def.subcat_functional) == target.def.subcat_functional:
		return int(attacker.attack * ELEMENT_MULTIPLIER)
	return attacker.attack


func _kill(item: BattleFighter, killer: BattleFighter) -> void:
	item.dead = true
	item.attacking = false
	item.forced_action = -1
	if item.ability != null:
		item.ability.on_died(self, item)
	if killer != null and killer.ability != null:
		killer.ability.on_killed(self, killer, item)
	died.emit(item, killer)
	if item.is_unit():
		item.walk_point = null
		item.path.clear()
		item.remove_frames = DEAD_UNIT_FRAMES
	elif item.team != BattleFighter.Team.PLAYER or (not in_own_village and item.def.cost_type != "c" and item.def.subcat_functional != SUBCAT_TOWN_HALL):
		# In battles away from the village, a destroyed building leaves the map;
		# the town hall and buildings that cost cash stay as ruins. In the own
		# village all buildings of the player stay: they burn until repaired.
		_remove(item)
	for other: BattleFighter in item.targeted_by.duplicate():
		if other.is_unit() and other.target == item and not other.dead:
			if other.ai.collective != null:
				other.ai.collective.on_target_dead(self, other, item)
			other.ai.on_target_dead(self, other, item.tile)


func _remove(item: BattleFighter) -> void:
	if not item in fighters:
		return
	fighters.erase(item)
	if item in _domes:
		_domes.erase(item)
		for tower: BattleFighter in _enhanced[item]:
			tower.attack_interval = tower.def.attack_interval
		_enhanced.erase(item)
	_removed.append(item)
	set_target(item, null)
	for tile: Vector2i in _tiles.keys():
		if _tiles[tile] == item:
			_tiles.erase(tile)
	if not item.is_unit():
		var area := item.footprint()
		for x in range(area.position.x, area.end.x):
			for y in range(area.position.y, area.end.y):
				_blocked.erase(Vector2i(x, y))
	removed.emit(item)


## The client calls the units of the same side on the rings around the tile of
## an attacked item, from the nearest ring out. Corner tiles get two calls.
func _call_for_help(item: BattleFighter, attacker: BattleFighter) -> void:
	var centre := item.tile
	for ring in range(1, HELP_RINGS + 1):
		for x in range(centre.x - ring, centre.x + ring + 1):
			_ask_for_help(Vector2i(x, centre.y - ring), item, attacker)
			_ask_for_help(Vector2i(x, centre.y + ring), item, attacker)
		for y in range(centre.y - ring, centre.y + ring + 1):
			_ask_for_help(Vector2i(centre.x - ring, y), item, attacker)
			_ask_for_help(Vector2i(centre.x + ring, y), item, attacker)


func _ask_for_help(tile: Vector2i, item: BattleFighter, attacker: BattleFighter) -> void:
	var other: BattleFighter = _tiles.get(tile)
	if other != null and other.team == item.team and other.is_unit() and not other.dead:
		other.ai.on_ally_attacked(self, other, attacker)


## The tile from which unit attacks target: on the ring at the range of the
## unit around the target, the free tile nearest to the unit.
func _formation_tile(target: BattleFighter, unit: BattleFighter) -> Variant:
	var size := Vector2i(target.def.width, target.def.height)
	var centre := target.tile - size / 2
	var even := 1 if size.x % 2 == 0 else 0
	for ring in range(unit.attack_range + size.x / 2, IsoGrid.MAP_TILES):
		var best: Variant = null
		var best_squared := 0
		for tile in BattleFormation.ring_tiles(centre, ring, even):
			if not (_is_standable(tile) or _tiles.get(tile) == unit):
				continue
			var offset := tile - unit.tile
			var squared := offset.x * offset.x + offset.y * offset.y
			if best == null or squared < best_squared:
				best = tile
				best_squared = squared
		if best != null:
			return best
	return null


func _is_walkable(tile: Vector2i) -> bool:
	return _on_map(tile) and not _blocked.has(tile)


## A unit can stand on a tile without items, or on a flat item such as a road.
func _is_standable(tile: Vector2i) -> bool:
	if not _on_map(tile) or _water.has(tile):
		return false
	var item: BattleFighter = _tiles.get(tile)
	return item == null or item.def.elevation == 0


func _random_free_tile_near(tile: Vector2i) -> Variant:
	for ring in range(1, FREE_TILE_RINGS + 1):
		var free: Array[Vector2i] = []
		for x in range(tile.x - ring, tile.x + ring + 1):
			for y in [tile.y + ring, tile.y - ring]:
				if is_free(Vector2i(x, y)):
					free.append(Vector2i(x, y))
		for y in range(tile.y - ring + 1, tile.y + ring):
			for x in [tile.x - ring, tile.x + ring]:
				if is_free(Vector2i(x, y)):
					free.append(Vector2i(x, y))
		if not free.is_empty():
			return free[rng.randi_range(0, free.size() - 1)]
	return null


func _is_surrounded_by_towers(building: BattleFighter) -> bool:
	if _towers < SURROUNDED_TOWER_COUNT:
		return false
	for x in range(building.tile.x - 1, building.tile.x + 2):
		for y in range(building.tile.y - 1, building.tile.y + 2):
			var other: BattleFighter = _tiles.get(Vector2i(x, y))
			if other == null or other.is_unit() or other.def.subcat_functional != SUBCAT_TOWER:
				return false
	return true


## The client measures a timed shot from its aim point to the tiles of the
## target, including one more row and column than the footprint.
func _pixel_distance(point: Vector2, item: BattleFighter) -> float:
	var nearest := float(IsoGrid.MAP_TILES)
	for x in range(item.tile.x - item.def.width, item.tile.x + 1):
		for y in range(item.tile.y - item.def.height, item.tile.y + 1):
			nearest = minf(nearest, point.distance_to(IsoGrid.tile_to_map(Vector2i(x, y))))
	return nearest


func _target_score(item: BattleFighter, squared: int) -> int:
	var score := SCORE_BASE - squared - (NO_ATTACK_PENALTY if item.def.attack == 0 else 0)
	if item.is_unit():
		return score + SCORE_UNIT
	if item.def.subcat_functional == SUBCAT_TOWN_HALL:
		return score + SCORE_TOWN_HALL
	if item.def.collect > 0:
		return score + SCORE_PRODUCER
	if item.attack > 0:
		return score + SCORE_ATTACKER
	return -1


## The tiles of a flying unit from start (not included) to goal: diagonal steps first.
static func _line(start: Vector2i, goal: Vector2i) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	var tile := start
	while tile != goal:
		tile += (goal - tile).sign()
		result.append(tile)
	return result


static func _on_map(tile: Vector2i) -> bool:
	return Rect2i(0, 0, IsoGrid.MAP_TILES, IsoGrid.MAP_TILES).has_point(tile)


static func _opponent(team: BattleFighter.Team) -> BattleFighter.Team:
	return BattleFighter.Team.ENEMY if team == BattleFighter.Team.PLAYER else BattleFighter.Team.PLAYER
