class_name BattleScreen
extends Node2D
## A battle on the screen. It runs the BattleSim at the frame rate of the client
## and turns the mouse into orders, as the client does:
##
## - A click on a unit of the player selects it. A second click on it within one
##   second selects the units of the same kind within 10 tiles of it.
## - A drag that starts on a unit, or after the space bar, draws a box and
##   selects the units of the player in it. Other drags move the map.
## - A click on the ground or on an enemy sends the selected units there, see
##   BattleSim.order(). A click on the ground without selected units, or on an
##   own building, changes the selection.
##
## The item under the mouse is the unit whose graphic is under it, else the
## building on the tile under it. The client tests the pixels of the graphics.
##
## The bottom bar (BattleBar) has the same tools: select_all(),
## select_specials() and start_selection_tool().

const FRAME_SECONDS := 1.0 / 30.0
const DOUBLE_CLICK_MSEC := 1000
const SAME_KIND_RADIUS := 10  ## Tiles.
const SAME_KIND_MAX_UNITS := 50
## Select Specials also takes the units with more life than this.
const SPECIALS_MIN_LIFE := 1000

## Kinds of units for the double click, in the order in which the client tests
## them. A unit belongs to the first kind that fits it.
enum Kind { NONE, HEALER, ENGINEER, MONK, MELEE, WORKER, RANGED, SIEGE, KAMIKAZE, FOREST, LIGHT, FIRE, SOUL, WATER }
const HEALERS: Array[int] = [502, 590, 866, 886]
const ENGINEER := 570
const MONK := 569
const MELEE_SUBCATS: Array[int] = [72, 78, 79, 77]  # Clerics, footmen, mounted, special: with range 1
const RANGED_SUBCATS: Array[int] = [80, 79]  # Archers, mounted: with a longer range
const SUBCAT_PEASANT := 71
const SUBCAT_SIEGE := 81
const SUBCAT_KAMIKAZE := 89
const ELEMENT_KINDS := {96: Kind.FOREST, 92: Kind.LIGHT, 95: Kind.FIRE, 94: Kind.SOUL, 93: Kind.WATER}

signal stepped  ## The battle ran one frame.
signal selection_changed(selected: Array[BattleFighter])
signal item_clicked(item: BattleFighter)  ## The player clicked an item that is not theirs and that they cannot attack now.

var sim: BattleSim
var paused := false  ## A paused battle does not run and takes no orders, as under a window of the client.
var takes_orders := true  ## False: the battle runs, but the player cannot give orders.
var _view: BattleView
var _selected: Array[BattleFighter] = []
var _time := 0.0
var _press := Vector2.INF  # Screen position of the left button press, or INF.
var _press_map := Vector2.ZERO
var _boxing := false
var _selection_tool := false  # The space bar makes the next drag a selection box.
var _last_click: BattleFighter
var _last_click_msec := 0


## numbers: where the floating numbers of the battle show, or null for none.
func _init(battle: BattleSim, view: BattleView, numbers: NumberLayer) -> void:
	sim = battle
	_view = view
	BattleSounds.listen(sim)
	if numbers != null:
		sim.numbers_shown.connect(func(fighter: BattleFighter, values: Array, scale_factor: float, life: int, shift: Vector2) -> void:
			numbers.show_numbers(view.screen_point(fighter) + shift, values, scale_factor, life))
	sim.removed.connect(func(fighter: BattleFighter) -> void:
		if fighter in _selected:
			_selected.erase(fighter)
			selection_changed.emit(_selected))


## A battle for trying the battle rules and controls until the quests come:
## the items of map are the enemies, except the neutral items, and the units of
## the player start in the middle of the land area with the fewest items. The
## shots start and aim at the points of the graphics in sprites.
static func practice_battle(map: Village, player: Village, config: GameConfig, sprites: SpriteLibrary, rng: RandomNumberGenerator) -> BattleSim:
	var battle := BattleSim.new(rng)
	for placed in map.items:
		var def := config.get_item(placed.item_id)
		if def != null:
			var fighter := battle.add_item(def, placed.tile, BattleFighter.Team.NEUTRAL if def.race == "n" else BattleFighter.Team.ENEMY)
			fighter.frame = placed.frame
			fighter.graphic = BattleGraphic.of(sprites.get_sprite(def.img_name), def.is_unit(), placed.frame)
	var units := player.items.filter(func(placed: Village.PlacedItem) -> bool: return player.is_own_unit(placed))
	var counts := {}
	for placed in map.items:
		var area := placed.tile / IsoGrid.LAND_TILES
		counts[area] = counts.get(area, 0) + 1
	var emptiest := Vector2i.ZERO
	for y in IsoGrid.LAND_AREAS:
		for x in IsoGrid.LAND_AREAS:
			if counts.get(Vector2i(x, y), 0) < counts.get(emptiest, 0):
				emptiest = Vector2i(x, y)
	var start := emptiest * IsoGrid.LAND_TILES + Vector2i(IsoGrid.LAND_TILES / 2, IsoGrid.LAND_TILES / 2)
	var is_free := func(tile: Vector2i) -> bool: return battle.fighter_at(tile) == null and Rect2i(0, 0, IsoGrid.MAP_TILES, IsoGrid.MAP_TILES).has_point(tile)
	var tiles := BattleFormation.square_tiles(start, units.size(), is_free)
	for i in tiles.size():
		var def := config.get_item(units[i].item_id)
		battle.add_item(def, tiles[i], BattleFighter.Team.PLAYER).graphic = BattleGraphic.of(sprites.get_sprite(def.img_name), true, 0)
	return battle


func _process(delta: float) -> void:
	if paused:
		return
	_time += delta
	while _time >= FRAME_SECONDS:
		_time -= FRAME_SECONDS
		sim.step()
		stepped.emit()


func _unhandled_input(event: InputEvent) -> void:
	if paused or not takes_orders:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_SPACE:
		_selection_tool = true
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		var point: Vector2 = make_input_local(event).position
		_view.show_hovered(_item_at(point))
		if _boxing:
			_view.show_box(Rect2(_press_map, Vector2.ZERO).expand(point))
			get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		var point: Vector2 = make_input_local(event).position
		if event.pressed:
			_press = event.position
			_press_map = point
			var under := _item_at(point)
			_boxing = _selection_tool or (under != null and under.is_unit() and under.team == BattleFighter.Team.PLAYER)
		elif _press != Vector2.INF:
			var dragged: bool = event.position.distance_to(_press) > VillageView.CLICK_MAX_DISTANCE
			if dragged and _boxing:
				_select(_view.units_in_box(Rect2(_press_map, Vector2.ZERO).expand(point)).filter(_is_own_unit))
				_selection_tool = false
			elif not dragged:
				_click(point)
			_press = Vector2.INF
			_boxing = false
			_view.show_box(Rect2())


func _click(point: Vector2) -> void:
	var tile := IsoGrid.map_to_tile(point)
	var item := _item_at(point)
	if item != null and item.team == BattleFighter.Team.PLAYER:
		var double := item == _last_click and item in _selected and Time.get_ticks_msec() - _last_click_msec <= DOUBLE_CLICK_MSEC
		_last_click = item
		_last_click_msec = Time.get_ticks_msec()
		_select(_same_kind_units(item) if double and item.is_unit() else [item])
		return
	var group: Array[BattleFighter] = []
	group.assign(_selected.filter(func(fighter: BattleFighter) -> bool: return fighter.is_unit() and fighter.team == BattleFighter.Team.PLAYER))
	if not group.is_empty() and (item == null or item.team == BattleFighter.Team.ENEMY):
		# The graphic of a unit covers other tiles than its own: the order goes to the tile of the enemy.
		sim.order(group, item.tile if item != null else tile)
		SoundPlayer.play(SoundEffect.ROLL_OVER)  # The client plays it for each move order of the player.
	elif item == null:
		_select([])
	else:
		# A click on an enemy without units of the player, or on a neutral
		# item, selects it, so that its health shows.
		_select([item])
		item_clicked.emit(item)


## Select All of the bottom bar (IsoEngine.selectAllUnits): the living units
## of the player, with the most life first.
func select_all() -> void:
	if paused or not takes_orders:
		return
	var units := _own_units()
	units.sort_custom(func(a: BattleFighter, b: BattleFighter) -> bool: return a.max_life() > b.max_life())
	_select(units)


## Select Specials of the bottom bar (IsoEngine.selectSpecialUnits): the
## special units of the player and its units with more than
## SPECIALS_MIN_LIFE life, with the highest attack first. Without such units
## nothing stays selected.
func select_specials() -> void:
	if paused or not takes_orders:
		return
	var units := _own_units().filter(func(unit: BattleFighter) -> bool:
		return SpecialUnitTable.has(unit.def.id) or unit.max_life() > SPECIALS_MIN_LIFE)
	units.sort_custom(func(a: BattleFighter, b: BattleFighter) -> bool: return a.attack > b.attack)
	_select(units)


## A click on a portrait of the selection panel selects only its unit
## (Portrait.clickItem).
func select_units(fighters: Array) -> void:
	if not paused and takes_orders:
		_select(fighters)


## The mouse is over the portrait of fighter in the panel, or over no
## portrait (null): the item lights up as under the mouse on the map.
func hover_unit(fighter: BattleFighter) -> void:
	_view.show_portrait_hovered(fighter)


## The square tool of the bottom bar: the next drag selects the units in a
## box, as after the space bar.
func start_selection_tool() -> void:
	if not paused and takes_orders:
		_selection_tool = true


## The pointer of the bottom bar ends the square tool (GuiManager.openMouseMenu).
func stop_selection_tool() -> void:
	_selection_tool = false


func _own_units() -> Array[BattleFighter]:
	var units: Array[BattleFighter] = []
	units.assign(sim.fighters.filter(func(fighter: BattleFighter) -> bool:
		return fighter.is_unit() and not fighter.dead and _is_own_unit(fighter)))
	return units


## The living item under point, or null.
func _item_at(point: Vector2) -> BattleFighter:
	var unit := _view.unit_at(point)
	if unit != null:
		return unit
	var item := sim.fighter_at(IsoGrid.map_to_tile(point))
	return item if item != null and not item.dead and not item.is_unit() else null


func _select(fighters: Array) -> void:
	_selected.assign(fighters)
	_view.show_selection(_selected)
	selection_changed.emit(_selected)


func _is_own_unit(fighter: BattleFighter) -> bool:
	return fighter.team == BattleFighter.Team.PLAYER


## The units of the player of the kind of unit within SAME_KIND_RADIUS tiles,
## nearest first. A unit of no kind selects nothing new.
func _same_kind_units(unit: BattleFighter) -> Array:
	var kind := kind_of(unit)
	if kind == Kind.NONE:
		return _selected
	var found := []
	for other in sim.fighters:
		var squared := (other.tile - unit.tile).length_squared()
		if other.is_unit() and not other.dead and other.team == unit.team and squared <= SAME_KIND_RADIUS * SAME_KIND_RADIUS and kind_of(other) == kind:
			found.append([squared, found.size(), other])
	found.sort()
	return found.slice(0, SAME_KIND_MAX_UNITS).map(func(entry: Array) -> BattleFighter: return entry[2])


static func kind_of(unit: BattleFighter) -> Kind:
	return _kind(unit.def, unit.attack_range)


## The kind of a unit outside a battle, for the double click in the village.
static func kind_of_item(def: GameConfig.ItemDef) -> Kind:
	return _kind(def, def.attack_range)


static func _kind(def: GameConfig.ItemDef, attack_range: int) -> Kind:
	var subcat := def.subcat_functional
	if def.id in HEALERS:
		return Kind.HEALER
	if def.id == ENGINEER:
		return Kind.ENGINEER
	if def.id == MONK:
		return Kind.MONK
	if subcat in MELEE_SUBCATS and attack_range <= 1:
		return Kind.MELEE
	if subcat == SUBCAT_PEASANT:
		return Kind.WORKER
	if subcat in RANGED_SUBCATS and attack_range > 1:
		return Kind.RANGED
	if subcat == SUBCAT_SIEGE:
		return Kind.SIEGE
	if subcat == SUBCAT_KAMIKAZE:
		return Kind.KAMIKAZE
	return ELEMENT_KINDS.get(subcat, Kind.NONE)
