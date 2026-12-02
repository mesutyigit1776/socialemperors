class_name UiLibrary
extends RefCounted
## The windows of the client that the import (UiImport) wrote to <data>/ui:
## their sprites without the named parts, the named parts, the named buttons,
## the fonts of the text fields and the pictures of the windows. The port draws
## the sprites, buttons and fonts from windows.swf with the extension FlashArt.
## UiClip shows a window.

## The copy of the SWF file with the windows, see UiImport.
const WINDOWS_FILE := "windows.swf"
const BUTTON_STATES := {"up": 0, "over": 1, "down": 2}

var _dir: String
var _art: FlashArt
var _frame_cache: FrameCache
var _on_map := false
var _data_dir: String
var _folder: String
var _map_copy: UiLibrary  # See for_map().
var _others := {}  # [folder, on map] -> UiLibrary, see other().
var _frames: Dictionary = {}  # Sprite id -> SpriteLibrary.Frames.
var _frame_rects: Dictionary = {}  # Sprite id -> Array[Rect2], see clip_rect().
var _button_images: Dictionary = {}  # [button id, state, scale] -> Texture2D, or null.
var _symbols: Dictionary = {}  # Symbol name -> sprite id.
var _clips: Dictionary = {}  # Sprite id (int) -> {"origin": Vector2 or null, "frames": [[part, ...], ...], "labels": {label: frame}}
var _buttons: Dictionary = {}  # Button id (int) -> top-left of its images (Vector2).
var _textures: Dictionary = {}  # Path -> Texture2D, or null for a missing file.
var _fonts: Dictionary = {}  # Font id -> Font.
var _text_layouts: Dictionary = {}  # Font id -> FlashTextLayout.
var _font_ids: Dictionary = {}  # Font name -> font id, for the texts that the client makes in code.


## Returns null and reports an error when <data_dir>/<folder>/layout.json is
## missing or not valid. The folder "ui/cast" has the banner of a cast spell.
## frames: keeps the frames of the sprites. on_map: the clips are on the map
## (health bars, selection marks), so their frames are drawn at the scale of
## the map, see FrameCache.
static func load_from(data_dir: String, frames: FrameCache, folder := "ui", on_map := false) -> UiLibrary:
	var path := data_dir.path_join(folder).path_join("layout.json")
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (data is Dictionary and data.get("symbols") is Dictionary and data.get("clips") is Dictionary):
		push_error("Cannot read the windows of the client from '%s'. Import the game files again." % path)
		return null
	var library := UiLibrary.new()
	library._dir = data_dir.path_join(folder)
	library._frame_cache = frames
	library._on_map = on_map
	library._data_dir = data_dir
	library._folder = folder
	for name: String in data["symbols"]:
		library._symbols[name] = int(data["symbols"][name])
	for key: String in data["clips"]:
		var clip: Variant = data["clips"][key]
		if not (key.is_valid_int() and clip is Dictionary and clip.get("frames") is Array):
			push_error("'%s' has an incorrect sprite %s." % [path, key])
			return null
		for frame: Variant in clip["frames"]:
			for part: Variant in frame if frame is Array else []:
				if part is Dictionary and part.get("text") is Dictionary and not part["text"].has("leading"):
					# An import from before the leading of the text fields.
					push_error("'%s' is from an older import. Import the game files again." % path)
					return null
		var origin: Variant = clip.get("origin")
		library._clips[key.to_int()] = {
			"origin": Vector2(origin[0], origin[1]) if origin is Array and origin.size() == 2 else null,
			"frames": clip["frames"],
			"labels": clip.get("labels", {}) if clip.get("labels", {}) is Dictionary else {},
		}
	# A few window graphics have parts that mix with what is behind the window
	# (multiply, overlay and others): FlashArt draws them as layers, as for the
	# map, and UiClip mixes them with the screen (FrameMaterial).
	library._art = FlashArt.open_map(library._dir.path_join(WINDOWS_FILE)) if FileAccess.file_exists(library._dir.path_join(WINDOWS_FILE)) else null
	if library._art == null:
		push_error("'%s' is missing. Import the game files again." % library._dir.path_join(WINDOWS_FILE))
		return null
	var buttons: Variant = data.get("buttons", {})
	for key: String in buttons if buttons is Dictionary else {}:
		if not key.is_valid_int():
			push_error("'%s' has an incorrect button %s." % [path, key])
			return null
		library._buttons[key.to_int()] = library._art.canvas(key.to_int()).position
	var fonts: Variant = data.get("fonts", {})
	for name: String in fonts if fonts is Dictionary else {}:
		library._font_ids[name] = int(fonts[name])
	for name: String in library._symbols:
		if not library._clips.has(library._symbols[name]):
			push_error("'%s' has no sprite for the window %s." % [path, name])
			return null
	return library


func has_symbol(name: String) -> bool:
	return _symbols.has(name)


## A new node that shows the window or part of the client with this name, see UiImport.
func make(symbol: String) -> UiClip:
	return UiClip.new(self, _symbols[symbol])


## A symbol as a graphic of the map that plays its clips, for a ClipSprite:
## for example the dome over a selected dome building.
func map_graphic(symbol: String) -> SpriteLibrary.ItemSprite:
	return SpriteLibrary.item_sprite(_art, _symbols[symbol], _frame_cache, true)


## Frame (from 0) of a symbol drawn at scale on an image of the part that it
## covers, for a mouse pointer, which takes an image and not a node:
## [Image, the registration point of the symbol in the image], or [] when
## the import has no such symbol or the frame draws nothing.
func frame_image(symbol: String, frame: int, scale: float) -> Array:
	if not _symbols.has(symbol):
		return []
	var id: int = _symbols[symbol]
	var area := _art.frame_area(id, frame)
	var image := _art.render(id, frame, scale) if area.size != Vector2i.ZERO else null
	if image == null:
		return []
	# A frame with parts that mix with the map has its layers one below the other; the first is the normal image.
	var layers := maxi((image.get_meta(&"blend_modes", PackedByteArray()) as PackedByteArray).size(), 1)
	if layers > 1:
		image = image.get_region(Rect2i(0, 0, image.get_width(), image.get_height() / layers))
	return [image, (-_art.canvas(id).position - Vector2(area.position)) * scale]


## A picture of the windows, for example "quests_manager_img_1.jpg", or null.
func image(name: String) -> Texture2D:
	return _texture(_dir.path_join("images").path_join(name))


## The small picture of a unit that the windows show, for example a lost unit, or null.
func thumb(img_name: String) -> Texture2D:
	return _texture(_dir.path_join("thumbs/%s.jpg" % img_name))


func clip_frames(sprite_id: int) -> Array:
	return _clips[sprite_id]["frames"]


## The top-left corner of the frame images of the sprite, relative to its
## registration point, or null when the sprite has nothing besides its parts.
func clip_origin(sprite_id: int) -> Variant:
	return _clip_frames(sprite_id).origin if _clips[sprite_id]["origin"] != null else null


## The frame (from 0) of the sprite with this label, or -1.
func clip_label(sprite_id: int, label: String) -> int:
	return int(_clips[sprite_id]["labels"].get(label, -1))


## The image of a button in state "up", "over" or "down", or null. scale:
## the scale of the window (see UiScale); the texture has the size at scale 1.
func button_image(button_id: int, state: String, scale: float) -> Texture2D:
	var key := [button_id, state, scale]
	if not _button_images.has(key):
		var image := _art.render_button(button_id, BUTTON_STATES[state], scale)
		var texture := ImageTexture.create_from_image(image) if image != null else null
		if texture != null:
			texture.set_size_override(_art.canvas(button_id).size)
		_button_images[key] = texture
	return _button_images[key]


## The top-left corner of the images of a button, relative to its registration point.
func button_origin(button_id: int) -> Vector2:
	return _buttons.get(button_id, Vector2.ZERO)


## The bounds of frame (from 0) of the sprite without its parts, as Flash
## measures them: only this frame, and without the space in which filters draw
## outside the shapes. The image of clip_image() covers all frames and that
## space. An empty Rect2 when the frame draws nothing.
func clip_rect(sprite_id: int, frame: int) -> Rect2:
	if not _frame_rects.has(sprite_id):
		_frame_rects[sprite_id] = _art.frame_rects(sprite_id)
	var rects: Array = _frame_rects[sprite_id]
	return rects[frame] if frame < rects.size() else Rect2()


## The image of frame (from 0) of the sprite without its parts, or null.
func clip_image(sprite_id: int, frame: int) -> Texture2D:
	if _clips[sprite_id]["origin"] == null:
		return null
	return _clip_frames(sprite_id).get_frame(frame)


## The font of a text field, or the default font when the import has no file for it.
func font(font_id: Variant) -> Font:
	if font_id == null:
		return ThemeDB.fallback_font
	if not _fonts.has(font_id):
		var data := _art.font_data(int(font_id))
		var file := FontFile.new()
		file.data = data
		_fonts[font_id] = file if not data.is_empty() else ThemeDB.fallback_font
	return _fonts[font_id]


## How Flash lays out the texts of a font of the client, for its text fields.
func text_layout(font_id: Variant) -> FlashTextLayout:
	if not _text_layouts.has(font_id):
		_text_layouts[font_id] = FlashTextLayout.new(_art.font_advances(int(font_id)), _art.font_line_metrics(int(font_id)))
	return _text_layouts[font_id]


## The same library for clips on the map, whose frames are drawn at the
## scale of the map (see load_from()). Null when it cannot be loaded.
func for_map() -> UiLibrary:
	if _on_map:
		return self
	if _map_copy == null:
		_map_copy = UiLibrary.load_from(_data_dir, _frame_cache, _folder, true)
	return _map_copy


## The library of another folder of the same data, for example "ui/dome" on
## the map or "ui/anim_win" in a window. Null when it cannot be loaded.
func other(folder: String, on_map := false) -> UiLibrary:
	var key := [folder, on_map]
	if not _others.has(key):
		_others[key] = UiLibrary.load_from(_data_dir, _frame_cache, folder, on_map) if FileAccess.file_exists(_data_dir.path_join(folder).path_join("layout.json")) else null
	return _others[key]


## A font of the client by its name, for example "Arial Rounded MT Bold", for
## a text that the client makes in code (TextFieldUtil.getEmbeddedFontName).
func named_font(name: String) -> Font:
	return font(_font_ids.get(name))


func _clip_frames(sprite_id: int) -> SpriteLibrary.Frames:
	if not _frames.has(sprite_id):
		_frames[sprite_id] = SpriteLibrary.Frames.new(_art, sprite_id, _art.frame_count(sprite_id), _frame_cache, _on_map)
	return _frames[sprite_id]


func _texture(path: String) -> Texture2D:
	if not _textures.has(path):
		var image := Image.load_from_file(path) if FileAccess.file_exists(path) else null
		_textures[path] = ImageTexture.create_from_image(image) if image != null else null
		if image == null:
			push_warning("The window image '%s' is missing. Import the game files again." % path)
	return _textures[path]
