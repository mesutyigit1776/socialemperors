class_name VillageBattleScreen
extends Node2D
## A fight in the village on the screen (VillageBattle): the village as a
## battle map with the controls of the battles (BattleScreen), the bottom bar
## with the panel of the selected units (BattleBar) and the spell book. In
## the client the fight is a part of the normal village, with the whole HUD of
## the village. The port shows the village as a battle until the fight ends,
## with the HUD of the village (VillageHud.set_fighting()) and the buttons of
## the village in the bottom bar; the player cannot build in this time.
##
## A captain's line shows in a speech bubble over the unit
## (BattleView.say()). The client shows no special bar for these fights; the
## port shows a line under the top bars of the HUD with the number of enemies
## (STATUS_TEXT).

signal closed  ## The fight ended; the owner applies VillageBattle.apply().
signal village_changed  ## A spell changed the mana or the spells of the village; the owner saves it.

const STATUS_TEXT := "Enemies in your village: %d"
## The line is this far from the top, under the cash of the HUD.
const STATUS_Y := 88.0
## The bar, the spell book and the line of the fight are over the HUD of the
## village (layer 1) and under the windows of the HUD (VillageHud.WINDOW_LAYER).
const LAYER := 2

var battle: VillageBattle
var _village: Village
var _config: GameConfig
var _view := BattleView.new()
var _camera := MapCamera.new()
var _screen: BattleScreen
var _bar: BattleBar
var _windows := CanvasLayer.new()
var _status := Label.new()
var _cast_ui: UiLibrary
var _spell_graphics: Dictionary
var _spells := {}  # Spell id -> BattleSpell of this fight.


## camera_position: where the village camera was, in map pixels.
## neighbours: the neighbour bar of the bottom bar, see BattleBar.
## hud: the HUD of the village, whose bottom bar the bar of the fight shows.
func _init(village_battle: VillageBattle, village: Village, ui: UiLibrary, cast_ui: UiLibrary, spell_graphics: Dictionary, config: GameConfig, sprites: SpriteLibrary, effects: SpriteLibrary, camera_position: Vector2, neighbours: NeighbourBar, hud: VillageHud, numbers: NumberLayer) -> void:
	battle = village_battle
	_village = village
	_config = config
	_cast_ui = cast_ui
	_spell_graphics = spell_graphics
	battle.sim.spell_graphics = spell_graphics
	battle.sim.spell_uses = village.spell_uses()
	add_child(_view)
	_view.show_battle(battle.sim, config, sprites, effects, VillageView.LAND_ITEM_BASE_ID + village.skin, VillageView.village_land_frames(village.owned_land), ui)
	_camera.position = camera_position
	add_child(_camera)
	# After the camera, so that it gets the mouse first: a selection box does not move the map.
	_screen = BattleScreen.new(battle.sim, _view, numbers)
	add_child(_screen)
	_screen.stepped.connect(_on_stepped)
	# The client plays the battle music while the items of the player are
	# attacked in the village, and the music of the town again when nobody
	# attacks (IsoFightingElement.recibirAtaque and IsoEngine).
	battle.sim.hit.connect(func(target: BattleFighter, _attacker: BattleFighter, _damage: int, _critical: bool) -> void:
		if target.team == BattleFighter.Team.PLAYER:
			SoundPlayer.play_music(SoundPlayer.Music.BATTLE))
	battle.ended.connect(func() -> void:
		_screen.paused = true
		closed.emit())
	battle.said.connect(_view.say)
	_windows.layer = LAYER
	add_child(_windows)
	_status.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE)
	_status.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.position.y = STATUS_Y
	_status.add_theme_color_override("font_color", Color.WHITE)
	_status.add_theme_color_override("font_outline_color", Color.BLACK)
	_status.add_theme_constant_override("outline_size", 4)
	_windows.add_child(_status)
	_bar = BattleBar.new(ui, config, neighbours, _screen, _camera)
	_bar.show_village_buttons(hud)
	_windows.add_child(_bar)
	if SpellBook.is_shown(village):
		# After the battle screen, so that it gets the mouse first while the player aims.
		var book := SpellBook.new(ui, cast_ui, config, village, _windows, numbers)
		book.cast_on = _cast
		book.marker_layer = _view.under_items()
		book.changed.connect(func() -> void: village_changed.emit())
		add_child(book)
	_update_status()


## The fight started with a click of the player on an enemy: the selected
## units of the player attack it, as the click would order in the client.
func order_attack(units: Array[Village.PlacedItem], target_tile: Vector2i) -> void:
	var fighters: Array[BattleFighter] = []
	for unit in units:
		var fighter := battle.fighter_of(unit)
		if fighter != null:
			fighters.append(fighter)
	battle.sim.order(fighters, target_tile)


## The units of the player that walked when the fight started go on to the
## end of their walk: in the client a walk of the player does not stop when
## enemies come (BattleAI.State.FORCED_MOVE). walks: unit -> tile.
func continue_walks(walks: Dictionary) -> void:
	for unit: Village.PlacedItem in walks:
		var fighter := battle.fighter_of(unit)
		if fighter != null:
			# Not BattleSim.order_walk(), which plays the sound of a new order.
			fighter.ai.state = BattleAI.State.FORCED_MOVE
			battle.sim.walk(fighter, walks[unit])


## The player clicked attack button id of the special unit in the village:
## the unit is selected in the fight and uses the button.
func use_button(unit: Village.PlacedItem, id: int) -> void:
	var fighter := battle.fighter_of(unit)
	if fighter != null:
		_screen.select_units([fighter])
		_bar.press_unit_button(id)


## Where the camera is, in map pixels; the village camera continues from there.
func camera_position() -> Vector2:
	return _camera.position


## The map of the fight, on which other screens can show things.
func map_view() -> BattleView:
	return _view


func _on_stepped() -> void:
	battle.update()
	if not battle.sim.fighters.any(func(fighter: BattleFighter) -> bool: return fighter.attacking and not fighter.dead):
		SoundPlayer.play_music(SoundPlayer.town_music(_village.race))
	if battle.sim.frame % BattleSim.FRAMES_PER_SECOND == 0:
		_update_status()


func _update_status() -> void:
	var enemies := battle.sim.fighters.filter(func(fighter: BattleFighter) -> bool: return fighter.is_unit() and not fighter.dead and fighter.team == BattleFighter.Team.ENEMY).size()
	_status.text = STATUS_TEXT % enemies


func _cast(spell: GameConfig.SpellDef, tile: Vector2i, level: int) -> void:
	if not _spells.has(spell.id):
		var created := BattleSpell.create(spell, _config, _spell_graphics.get(spell.img_name, {}))
		if created == null:
			return
		_spells[spell.id] = created
		_view.show_spell(created)
	_spells[spell.id].cast(battle.sim, tile, level)
