class_name MouseCursor
extends RefCounted
## The mouse pointer of the client. The client draws a frame of CursorMC at
## the mouse for some actions. In Ruffle, the pointer over an enemy is the
## sword (frame 4) while units of the player are selected, and the arrow
## without a selection. The port has the sword only. It gives the frame to the
## system as its pointer, at the scale of the window, because Godot shows the
## system pointer over the map and the HUD. Without CursorMC in the import
## (an import from before) the pointer stays the arrow.

const SYMBOL := "CursorMC"
const SWORD_FRAME := 3  ## From 0.

## The scale of the sword that the system shows, or 0 for the arrow. The
## pointer of the system is one for the whole game, so this is too.
static var _sword_scale := 0.0


## Shows the sword or the arrow. scale: the scale of the window (UiScale).
static func show_sword(ui: UiLibrary, shown: bool, scale: float) -> void:
	var wanted := scale if shown and ui != null else 0.0
	if wanted == _sword_scale:
		return
	_sword_scale = wanted
	var drawn := ui.frame_image(SYMBOL, SWORD_FRAME, scale) if wanted > 0 else []
	if drawn.is_empty():
		Input.set_custom_mouse_cursor(null)
		return
	var image: Image = drawn[0]
	# The tip of the sword is the registration point of CursorMC.
	var hotspot: Vector2 = drawn[1].clamp(Vector2.ZERO, Vector2(image.get_size() - Vector2i.ONE))
	Input.set_custom_mouse_cursor(image, Input.CURSOR_ARROW, hotspot)
