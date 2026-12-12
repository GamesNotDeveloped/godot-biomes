@tool
extends EditorPlugin

const BIOMES_SCRIPT := preload("./Biomes.gd")
const ENTRY_SCRIPT := preload("./BiomeScatterEntry.gd")
const BIOMES_PANEL_SCRIPT := preload("./BiomesPanel.gd")
const SERVER_NAME := "BiomesServer"
const SERVER_PATH := "res://addons/gnd_biomes/biomes_server.gd"
# no TerrainPatch3D (a forest demo script) and no icon of the demo project
const BIOMES_ICON: Texture2D = null
const PANEL_TITLE := "Biomes"
const OVERWRITE_SKIP := 0
const OVERWRITE_OVERWRITE := 1
const RESOLUTION_PRESETS := [256, 512, 1024]

var _current_biomes: Biomes
var _current_paint_target: Node3D
var _panel: VBoxContainer
var _biomes_panel: Control
# what a Biomes growing on a texture of its Terrain3D shows instead of the mask
var _terrain_texture_label: Label
var _billboard_separator: HSeparator
var _billboard_section: Label
var _billboard_row: HBoxContainer
var _billboard_resolution_option: OptionButton
var _billboard_output_dir_edit: LineEdit
var _billboard_output_dir_button: Button
var _generate_billboards_button: Button
var _generate_shadows_button: Button
var _generate_mids_button: Button
var _status_label: Label
var _save_dialog: FileDialog
var _billboard_dir_dialog: FileDialog
var _overwrite_dialog: ConfirmationDialog
var _clear_channel_dialog: ConfirmationDialog
var _overwrite_mode_option: OptionButton
var _stroke_active := false
var _stroke_before_image: Image
var _stroke_working_image: Image
var _last_painted_pixel := Vector2i(-1, -1)
var _pending_mask_path := ""
var _hover_screen_position := Vector2.ZERO
var _hover_world_position: Variant = null
var _billboard_generation_running := false


## The server growing the biomes, an autoload of the project the plugin is enabled in
func _enable_plugin() -> void:
    add_autoload_singleton(SERVER_NAME, SERVER_PATH)


func _disable_plugin() -> void:
    remove_autoload_singleton(SERVER_NAME)


func _enter_tree() -> void:
    add_custom_type("Biomes", "Node3D", BIOMES_SCRIPT, BIOMES_ICON)
    add_custom_type("BiomeScatterEntry", "Resource", ENTRY_SCRIPT, BIOMES_ICON)
    _build_panel()
    _build_file_dialog()
    _build_overwrite_dialog()
    _build_clear_channel_dialog()
    set_input_event_forwarding_always_enabled()
    set_force_draw_over_forwarding_enabled()
    # the panel follows terrain_texture as it is changed in the inspector
    EditorInterface.get_inspector().property_edited.connect(_on_property_edited)


func _exit_tree() -> void:
    EditorInterface.get_inspector().property_edited.disconnect(_on_property_edited)
    remove_custom_type("BiomeScatterEntry")
    remove_custom_type("Biomes")
    if _panel != null:
        remove_control_from_bottom_panel(_panel)
        _panel.queue_free()
    if _save_dialog != null:
        _save_dialog.queue_free()
    if _billboard_dir_dialog != null:
        _billboard_dir_dialog.queue_free()
    if _overwrite_dialog != null:
        _overwrite_dialog.queue_free()
    if _clear_channel_dialog != null:
        _clear_channel_dialog.queue_free()


func _handles(object: Object) -> bool:
    return object is Biomes


func _edit(object: Object) -> void:
    _current_biomes = object as Biomes
    _current_paint_target = object as Node3D
    _refresh_panel_state()


func _make_visible(visible: bool) -> void:
    if _panel != null:
        _panel.visible = visible and _current_paint_target != null


func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> int:
    if event is InputEventMouse:
        _hover_screen_position = event.position
        _hover_world_position = _intersect_mask_plane(camera, event.position) if _can_paint() else null
        update_overlays()

    if not _can_paint():
        return AFTER_GUI_INPUT_PASS

    if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
        if event.pressed:
            if _begin_stroke():
                _paint_at_screen_position(camera, event.position)
                return AFTER_GUI_INPUT_STOP
            return AFTER_GUI_INPUT_PASS

        if _stroke_active:
            _end_stroke()
            return AFTER_GUI_INPUT_STOP

    if event is InputEventMouseMotion and _stroke_active:
        _paint_at_screen_position(camera, event.position)
        return AFTER_GUI_INPUT_STOP

    return AFTER_GUI_INPUT_PASS


func _forward_3d_draw_over_viewport(overlay: Control) -> void:
    if not _can_paint():
        return
    if _hover_world_position == null:
        return

    var local_position := _current_paint_target.to_local(_hover_world_position as Vector3)
    var uv := _current_paint_target.call("local_to_mask_uv", local_position) as Vector2
    if uv.x < 0.0 or uv.x > 1.0 or uv.y < 0.0 or uv.y > 1.0:
        return

    var color := Color(0.2, 1.0, 0.3, 0.9) if _biomes_panel.mode_option.selected == 0 else Color(1.0, 0.25, 0.25, 0.9)
    var radius_px := maxf(_biomes_panel.get_brush_size() * 8.0, 6.0)
    overlay.draw_arc(_hover_screen_position, radius_px, 0.0, TAU, 48, color, 2.0, true)
    overlay.draw_circle(_hover_screen_position, 2.5, color)


func _build_panel() -> void:
    _panel = VBoxContainer.new()
    _panel.name = PANEL_TITLE

    _biomes_panel = BIOMES_PANEL_SCRIPT.new()
    _biomes_panel.paint_toggled.connect(_on_paint_toggled)
    _biomes_panel.create_mask_requested.connect(_on_create_mask_pressed)
    _biomes_panel.clear_requested.connect(_on_clear_channel_pressed)
    _biomes_panel.channel_selected.connect(_on_mask_channel_selected)
    _panel.add_child(_biomes_panel)

    _terrain_texture_label = Label.new()
    _terrain_texture_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _panel.add_child(_terrain_texture_label)

    _billboard_separator = HSeparator.new()
    _panel.add_child(_billboard_separator)

    _billboard_section = Label.new()
    _billboard_section.text = "Billboards"
    _panel.add_child(_billboard_section)

    _billboard_row = HBoxContainer.new()
    _panel.add_child(_billboard_row)

    _billboard_resolution_option = OptionButton.new()
    for resolution in RESOLUTION_PRESETS:
        _billboard_resolution_option.add_item("%sx%s" % [resolution, resolution], resolution)
    _billboard_resolution_option.selected = 1
    _billboard_row.add_child(_billboard_resolution_option)

    _billboard_output_dir_edit = LineEdit.new()
    _billboard_output_dir_edit.placeholder_text = "res://generated/biomes_billboards"
    _billboard_output_dir_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _billboard_output_dir_edit.text_submitted.connect(_on_billboard_output_dir_text_submitted)
    _billboard_output_dir_edit.focus_exited.connect(_on_billboard_output_dir_focus_exited)
    _billboard_row.add_child(_billboard_output_dir_edit)

    _billboard_output_dir_button = Button.new()
    _billboard_output_dir_button.text = "Choose Output Dir"
    _billboard_output_dir_button.pressed.connect(_on_choose_billboard_output_dir_pressed)
    _billboard_row.add_child(_billboard_output_dir_button)

    _generate_billboards_button = Button.new()
    _generate_billboards_button.text = "Generate Billboards"
    _generate_billboards_button.pressed.connect(_on_generate_billboards_pressed)
    _billboard_row.add_child(_generate_billboards_button)

    _generate_shadows_button = Button.new()
    _generate_shadows_button.text = "Generate Shadow Meshes"
    _generate_shadows_button.tooltip_text = "Each entry's model simplified, without wind, to cast its shadow alone (shadow.tscn)"
    _generate_shadows_button.pressed.connect(_on_generate_simplified_pressed.bind(BiomesBaker.Simplified.SHADOW))
    _billboard_row.add_child(_generate_shadows_button)

    _generate_mids_button = Button.new()
    _generate_mids_button.text = "Generate Mid Meshes"
    _generate_mids_button.tooltip_text = "Each entry's model simplified, with its own materials, drawn from Mid LOD Distance (mid.tscn)"
    _generate_mids_button.pressed.connect(_on_generate_simplified_pressed.bind(BiomesBaker.Simplified.MID))
    _billboard_row.add_child(_generate_mids_button)

    _status_label = _biomes_panel.get("status_label")

    add_control_to_bottom_panel(_panel, PANEL_TITLE)
    _panel.visible = false


func _build_file_dialog() -> void:
    _save_dialog = FileDialog.new()
    _save_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
    _save_dialog.access = FileDialog.ACCESS_RESOURCES
    _save_dialog.filters = PackedStringArray(["*.png ; PNG texture"])
    _save_dialog.file_selected.connect(_on_mask_file_selected)
    get_editor_interface().get_base_control().add_child(_save_dialog)

    _billboard_dir_dialog = FileDialog.new()
    _billboard_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
    _billboard_dir_dialog.access = FileDialog.ACCESS_RESOURCES
    _billboard_dir_dialog.dir_selected.connect(_on_billboard_output_dir_selected)
    get_editor_interface().get_base_control().add_child(_billboard_dir_dialog)


func _build_overwrite_dialog() -> void:
    _overwrite_dialog = ConfirmationDialog.new()
    _overwrite_dialog.title = "Generate Billboards"
    _overwrite_dialog.ok_button_text = "Generate"
    _overwrite_dialog.min_size = Vector2i(360, 0)
    _overwrite_dialog.confirmed.connect(_on_overwrite_dialog_confirmed)

    var container := VBoxContainer.new()
    container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _overwrite_dialog.add_child(container)

    var label := Label.new()
    label.text = "Choose what to do with entries that already have billboard output."
    label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    label.custom_minimum_size = Vector2(320.0, 0.0)
    container.add_child(label)

    _overwrite_mode_option = OptionButton.new()
    _overwrite_mode_option.fit_to_longest_item = false
    _overwrite_mode_option.add_item("Skip Existing", OVERWRITE_SKIP)
    _overwrite_mode_option.add_item("Overwrite Existing", OVERWRITE_OVERWRITE)
    _overwrite_mode_option.selected = 0
    container.add_child(_overwrite_mode_option)

    get_editor_interface().get_base_control().add_child(_overwrite_dialog)


func _build_clear_channel_dialog() -> void:
    _clear_channel_dialog = ConfirmationDialog.new()
    _clear_channel_dialog.title = "Clear Mask Channel"
    _clear_channel_dialog.ok_button_text = "Clear"
    _clear_channel_dialog.min_size = Vector2i(360, 0)
    _clear_channel_dialog.confirmed.connect(_on_clear_channel_confirmed)

    var label := Label.new()
    label.name = "Message"
    label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    label.custom_minimum_size = Vector2(320.0, 0.0)
    _clear_channel_dialog.add_child(label)

    get_editor_interface().get_base_control().add_child(_clear_channel_dialog)


func _refresh_panel_state() -> void:
    if _panel == null:
        return

    var has_target := _current_paint_target != null
    var has_biomes := _current_biomes != null
    _panel.visible = has_target
    # a Biomes growing on a texture of its Terrain3D has no mask to paint
    var terrain_texture_name := _get_terrain_texture_name()
    _biomes_panel.visible = terrain_texture_name.is_empty()
    _terrain_texture_label.visible = not terrain_texture_name.is_empty()
    _terrain_texture_label.text = "Grows on the Terrain3D texture \"%s\" (Terrain Texture in the inspector). Paint that texture on the terrain with Terrain3D's Paint Texture tool - the instances follow when a stroke ends." % terrain_texture_name
    if _biomes_panel != null:
        _biomes_panel.set_controls_enabled(has_target, _billboard_generation_running)
        _biomes_panel.set_mask_label("Mask" if has_biomes else "Grass Mask")
        _biomes_panel.set_selected_channel(_get_current_mask_channel())
    if _billboard_resolution_option != null:
        _billboard_resolution_option.disabled = not has_biomes or _billboard_generation_running
    if _billboard_output_dir_edit != null:
        _billboard_output_dir_edit.editable = has_biomes and not _billboard_generation_running
    if _billboard_output_dir_button != null:
        _billboard_output_dir_button.disabled = not has_biomes or _billboard_generation_running
    if _generate_billboards_button != null:
        _generate_billboards_button.disabled = not has_biomes or _billboard_generation_running
    if _generate_shadows_button != null:
        _generate_shadows_button.disabled = not has_biomes or _billboard_generation_running
    if _generate_mids_button != null:
        _generate_mids_button.disabled = not has_biomes or _billboard_generation_running

    if not has_target:
        _biomes_panel.set_status("Select a Biomes node to edit its mask.")
        if _biomes_panel != null:
            _biomes_panel.clear_target_state()
        if _billboard_output_dir_edit != null:
            _billboard_output_dir_edit.text = ""
        _hover_world_position = null
        update_overlays()
        return

    if _billboard_separator != null:
        _billboard_separator.visible = has_biomes
    if _billboard_section != null:
        _billboard_section.visible = has_biomes
    if _billboard_row != null:
        _billboard_row.visible = has_biomes

    if _billboard_generation_running:
        return

    var path := _current_paint_target.call("get_mask_texture_path") as String
    if has_biomes:
        _billboard_output_dir_edit.text = _current_biomes.billboard_output_dir
    if path.is_empty():
        _biomes_panel.set_status("No mask asset yet. Create one to enable 3D painting.")
    else:
        var channel := _get_current_mask_channel()
        _biomes_panel.set_status("Painting %s on %s" % [_channel_name(channel), path])


## the name of the Terrain3D texture the edited Biomes grows on; "" without one
func _get_terrain_texture_name() -> String:
    if _current_biomes == null or _current_biomes.terrain == null \
            or _current_biomes.terrain_texture == Biomes.TERRAIN_TEXTURE_ANYWHERE:
        return ""
    var assets: Resource = _current_biomes.terrain.get("assets")
    var texture: Resource = assets.get_texture(_current_biomes.terrain_texture) if assets != null else null
    return texture.name if texture != null else str(_current_biomes.terrain_texture)


func _on_property_edited(property: String) -> void:
    if property in ["terrain", "terrain_texture"] and _current_biomes != null:
        _refresh_panel_state()


func _can_paint() -> bool:
    if _current_paint_target == null:
        return false
    if not _get_terrain_texture_name().is_empty():
        return false
    if _billboard_generation_running:
        return false
    if not _biomes_panel.is_paint_enabled():
        return false
    if (_current_paint_target.call("get_mask_texture_path") as String).is_empty():
        return false
    return true


func _on_paint_toggled(enabled: bool) -> void:
    if not enabled:
        _hover_world_position = null
        if _stroke_active:
            _end_stroke()
    update_overlays()


func _on_mask_channel_selected(channel: int) -> void:
    if _current_paint_target == null:
        return
    _set_current_mask_channel(channel)
    _refresh_panel_state()


func _on_clear_channel_pressed() -> void:
    if _current_paint_target == null:
        return
    var message := _clear_channel_dialog.get_node("Message") as Label
    if message != null:
        message.text = "Clear %s channel from the current mask? This affects the whole texture." % _channel_name(_get_current_mask_channel())
    _clear_channel_dialog.popup_centered_clamped(Vector2i(380, 120))


func _begin_stroke() -> bool:
    if not _can_paint():
        return false

    _stroke_before_image = _current_paint_target.call("get_mask_image_copy")
    _stroke_working_image = _stroke_before_image.duplicate()
    _stroke_active = true
    _last_painted_pixel = Vector2i(-1, -1)
    return true


func _end_stroke() -> void:
    if not _stroke_active:
        return

    _stroke_active = false
    if _stroke_before_image == null or _stroke_working_image == null:
        return
    if _stroke_before_image.get_data() == _stroke_working_image.get_data():
        _current_paint_target.call("preview_mask_image", _stroke_before_image)
        return

    var undo_redo := get_undo_redo()
    undo_redo.create_action("Paint Biomes Mask")
    undo_redo.add_do_method(_current_paint_target, "set_mask_image", _stroke_working_image, true)
    undo_redo.add_undo_method(_current_paint_target, "set_mask_image", _stroke_before_image, true)
    undo_redo.commit_action()
    _refresh_current_mask_texture.call_deferred()


func _paint_at_screen_position(camera: Camera3D, screen_position: Vector2) -> void:
    if _current_paint_target == null or _stroke_working_image == null:
        return

    var world_position: Variant = _intersect_mask_plane(camera, screen_position)
    if world_position == null:
        return

    var local_position := _current_paint_target.to_local(world_position as Vector3)
    var uv := _current_paint_target.call("local_to_mask_uv", local_position) as Vector2
    if uv.x < 0.0 or uv.x > 1.0 or uv.y < 0.0 or uv.y > 1.0:
        return

    var pixel := Vector2i(
        int(round(uv.x * float(_stroke_working_image.get_width() - 1))),
        int(round(uv.y * float(_stroke_working_image.get_height() - 1)))
    )
    if pixel == _last_painted_pixel:
        return

    _last_painted_pixel = pixel
    var value: float = _biomes_panel.get_paint_value()
    if _current_paint_target.call(
        "paint_mask_circle_on_image",
        _stroke_working_image,
        local_position,
        _biomes_panel.get_brush_size(),
        value,
        _biomes_panel.get_brush_hardness(),
        _biomes_panel.get_brush_opacity()
    ):
        _current_paint_target.call("preview_mask_image", _stroke_working_image)


func _intersect_mask_plane(camera: Camera3D, screen_position: Vector2) -> Variant:
    if _current_paint_target == null:
        return null

    var ray_origin := camera.project_ray_origin(screen_position)
    var ray_direction := camera.project_ray_normal(screen_position)
    var terrain_hit := _intersect_current_target_surface(ray_origin, ray_direction)
    if terrain_hit != null:
        return terrain_hit

    var plane_origin := _current_paint_target.global_transform.origin
    var plane_normal := (_current_paint_target.global_transform.basis.orthonormalized() * Vector3.UP).normalized()
    var denominator := plane_normal.dot(ray_direction)
    if absf(denominator) < 0.0001:
        return null

    var distance := plane_normal.dot(plane_origin - ray_origin) / denominator
    if distance < 0.0:
        return null

    return ray_origin + ray_direction * distance


func _intersect_current_target_surface(ray_origin: Vector3, ray_direction: Vector3) -> Variant:
    # only a TerrainPatch3D of the forest demo was painted on its surface; a Biomes
    # mask is painted on its plane
    return null


func _on_create_mask_pressed() -> void:
    if _current_paint_target == null:
        return
    _save_dialog.current_dir = "res://"
    _save_dialog.current_file = "biomes_mask.png"
    _save_dialog.popup_centered_ratio(0.6)


func _on_mask_file_selected(path: String) -> void:
    if _current_paint_target == null:
        return

    var resolution: int = _biomes_panel.get_resolution()
    if _current_paint_target.call("create_mask_texture_file", path, resolution):
        _pending_mask_path = path
        _biomes_panel.set_status("Importing mask %s" % path)
        _import_and_assign_mask.call_deferred(path)
    else:
        _biomes_panel.set_status("Failed to create mask at %s" % path)


func _on_clear_channel_confirmed() -> void:
    if _current_paint_target == null:
        return
    var before_image := _current_paint_target.call("get_mask_image_copy") as Image
    if before_image == null or before_image.is_empty():
        return
    var after_image := before_image.duplicate()
    _clear_channel_in_image(after_image, _get_current_mask_channel())
    if before_image.get_data() == after_image.get_data():
        return

    var undo_redo := get_undo_redo()
    undo_redo.create_action("Clear Mask Channel")
    undo_redo.add_do_method(_current_paint_target, "set_mask_image", after_image, true)
    undo_redo.add_undo_method(_current_paint_target, "set_mask_image", before_image, true)
    undo_redo.commit_action()
    _refresh_current_mask_texture.call_deferred()
    _refresh_panel_state()


func _import_and_assign_mask(path: String) -> void:
    if _current_paint_target == null:
        return

    await _rescan_filesystem()

    var texture := ResourceLoader.load(path, "Texture2D", ResourceLoader.CACHE_MODE_REPLACE) as Texture2D
    if texture == null:
        _biomes_panel.set_status("Mask saved, but import failed for %s" % path)
        return

    _current_paint_target.call("assign_mask_texture", texture, true)
    _pending_mask_path = ""
    _biomes_panel.set_status("Created mask %s" % path)
    _refresh_panel_state()


func _refresh_current_mask_texture() -> void:
    if _current_paint_target == null:
        return
    var path := _current_paint_target.call("get_mask_texture_path") as String
    if path.is_empty():
        return

    await _rescan_filesystem()

    var texture := ResourceLoader.load(path, "Texture2D", ResourceLoader.CACHE_MODE_REPLACE) as Texture2D
    if texture == null:
        _biomes_panel.set_status("Mask refresh failed for %s" % path)
        return

    _current_paint_target.call("assign_mask_texture", texture, true)
    _refresh_panel_state()


func _on_generate_billboards_pressed() -> void:
    if _current_biomes == null or _billboard_generation_running:
        return
    _apply_billboard_output_dir_from_ui()
    _overwrite_mode_option.selected = 0
    _overwrite_dialog.popup_centered_clamped(Vector2i(360, 120))


func _on_choose_billboard_output_dir_pressed() -> void:
    if _current_biomes == null or _billboard_dir_dialog == null:
        return
    _billboard_dir_dialog.current_dir = _current_biomes.billboard_output_dir if not _current_biomes.billboard_output_dir.is_empty() else "res://"
    _billboard_dir_dialog.popup_centered_ratio(0.7)


func _on_billboard_output_dir_selected(path: String) -> void:
    if _current_biomes == null:
        return
    _set_billboard_output_dir(path)


func _on_billboard_output_dir_text_submitted(_text: String) -> void:
    _apply_billboard_output_dir_from_ui()


func _on_billboard_output_dir_focus_exited() -> void:
    _apply_billboard_output_dir_from_ui()


func _apply_billboard_output_dir_from_ui() -> void:
    if _current_biomes == null or _billboard_output_dir_edit == null:
        return
    _set_billboard_output_dir(_billboard_output_dir_edit.text)


func _set_billboard_output_dir(path: String) -> void:
    if _current_biomes == null:
        return
    var normalized := path.strip_edges()
    if normalized.is_empty():
        normalized = "res://generated/biomes_billboards"
    if not normalized.begins_with("res://"):
        normalized = "res://%s" % normalized.trim_prefix("/")
    normalized = normalized.rstrip("/")
    _current_biomes.billboard_output_dir = normalized
    if _billboard_output_dir_edit != null:
        _billboard_output_dir_edit.text = normalized


func _on_overwrite_dialog_confirmed() -> void:
    if _current_biomes == null or _billboard_generation_running:
        return
    var overwrite_mode := _overwrite_mode_option.get_selected_id()
    _generate_billboards_for_current_biomes.call_deferred(overwrite_mode)


func _generate_billboards_for_current_biomes(overwrite_mode: int) -> void:
    if _current_biomes == null:
        return

    var biomes := _current_biomes
    _billboard_generation_running = true
    _refresh_panel_state()
    _status_label.text = "Generating billboard assets for %s..." % biomes.name

    var generated := 0
    var skipped := 0
    var failed := 0
    var resolution := _billboard_resolution_option.get_selected_id()

    for index in range(biomes.entries.size()):
        var entry := biomes.entries[index]
        var result: Dictionary = await _generate_billboard_for_entry(biomes, entry, index, resolution, overwrite_mode)
        match String(result.get("status", "failed")):
            "generated":
                generated += 1
            "skipped":
                skipped += 1
            _:
                failed += 1

    await _rescan_filesystem()
    if is_instance_valid(biomes):
        biomes.regenerate()
    _billboard_generation_running = false
    _refresh_panel_state()
    _status_label.text = "Billboards: %s generated, %s skipped, %s failed." % [generated, skipped, failed]


func _generate_billboard_for_entry(biomes: Biomes, entry: BiomeScatterEntry, entry_index: int, resolution: int, overwrite_mode: int) -> Dictionary:
    if biomes == null or entry == null:
        return {"status": "failed"}

    var source: Dictionary = BiomesBaker.source_of(entry, entry_index)
    if source.is_empty():
        return {"status": "skipped"}

    var base_dir := "%s/%s/%s" % [
        _get_billboard_output_root(biomes),
        BiomesBaker.sanitize_asset_name(biomes.name),
        "%02d_%s" % [entry_index, source["name"]]
    ]
    var png_path := "%s/billboard.png" % base_dir
    var material_path := "%s/billboard_material.tres" % base_dir
    var scene_path := "%s/billboard.tscn" % base_dir
    if _should_skip_billboard_generation(entry, png_path, material_path, scene_path, overwrite_mode):
        source["root"].free()
        return {"status": "skipped"}

    if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(base_dir)) != OK:
        source["root"].free()
        return {"status": "failed"}

    var render_result: Dictionary = await BiomesBaker.billboard_image(source["root"], resolution, self,
            entry.billboard_ambient)
    source["root"].free()
    if render_result.is_empty():
        return {"status": "failed"}

    var image := render_result["image"] as Image
    if image.save_png(png_path) != OK:
        return {"status": "failed"}

    if ResourceSaver.save(BiomesBaker.billboard_material(image, source["name"]), material_path) != OK:
        return {"status": "failed"}
    var saved_material := ResourceLoader.load(material_path, "Material", ResourceLoader.CACHE_MODE_REPLACE) as Material
    if saved_material == null:
        return {"status": "failed"}

    var packed_scene := BiomesBaker.billboard_scene(saved_material, render_result["quad_size"], source["name"])
    if packed_scene == null or ResourceSaver.save(packed_scene, scene_path) != OK:
        return {"status": "failed"}

    var saved_scene := ResourceLoader.load(scene_path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE) as PackedScene
    if saved_scene == null:
        return {"status": "failed"}

    entry.billboard_scene = saved_scene
    if entry.billboard_lod_distance <= 0.0:
        entry.billboard_lod_distance = BiomesBaker.BILLBOARD_LOD_DISTANCE_DEFAULT
    return {"status": "generated"}


func _on_generate_simplified_pressed(kind: BiomesBaker.Simplified) -> void:
    if _current_biomes == null or _billboard_generation_running:
        return
    _apply_billboard_output_dir_from_ui()
    _generate_simplified_for_current_biomes.call_deferred(kind)


## The edited layer's simplified models of [param kind] (BiomesBaker.simplified()): each entry's model of
## SIMPLIFIED_MIN_TRIANGLES or more triangles, saved as <output dir>/<layer>/<entry>/shadow.tscn or mid.tscn and set as the
## entry's shadow_scene or mid_scene
func _generate_simplified_for_current_biomes(kind: BiomesBaker.Simplified) -> void:
    if _current_biomes == null:
        return
    var biomes := _current_biomes
    _billboard_generation_running = true
    _refresh_panel_state()
    var made := PackedStringArray()
    var is_shadow := kind == BiomesBaker.Simplified.SHADOW
    for index in biomes.entries.size():
        var entry := biomes.entries[index]
        if entry == null:
            continue
        var packed_scene := BiomesBaker.simplified(entry, index, kind)
        if packed_scene == null:
            continue
        var directory := "%s/%s/%02d_%s" % [_get_billboard_output_root(biomes),
                BiomesBaker.sanitize_asset_name(biomes.name), index, BiomesBaker.name_of(entry, index)]
        DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
        var path := directory.path_join("shadow.tscn" if is_shadow else "mid.tscn")
        if ResourceSaver.save(packed_scene, path) != OK:
            continue
        var saved := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE) as PackedScene
        if is_shadow:
            entry.shadow_scene = saved
        else:
            entry.mid_scene = saved
        made.append(BiomesBaker.name_of(entry, index))
    await _rescan_filesystem()
    _billboard_generation_running = false
    _refresh_panel_state()
    if is_instance_valid(biomes):
        biomes.regenerate()
    _status_label.text = "%s: %d (%s)." % ["Shadow meshes" if is_shadow else "Mid meshes", made.size(), ", ".join(made)]


func _should_skip_billboard_generation(entry: BiomeScatterEntry, png_path: String, material_path: String, scene_path: String, overwrite_mode: int) -> bool:
    if overwrite_mode == OVERWRITE_OVERWRITE:
        return false
    if entry.billboard_scene != null and _scene_has_mesh_instances(entry.billboard_scene):
        return true
    return FileAccess.file_exists(png_path) or FileAccess.file_exists(material_path) or FileAccess.file_exists(scene_path)


func _scene_has_mesh_instances(scene: PackedScene) -> bool:
    if scene == null:
        return false
    var instance := scene.instantiate()
    if instance == null:
        return false
    var has_mesh_instances := _node_has_mesh_instances(instance)
    instance.free()
    return has_mesh_instances


func _node_has_mesh_instances(node: Node) -> bool:
    if node is MeshInstance3D:
        return true
    for child in node.get_children():
        var child_node := child as Node
        if child_node == null:
            continue
        if _node_has_mesh_instances(child_node):
            return true
    return false


func _get_billboard_output_root(biomes: Biomes) -> String:
    if biomes == null:
        return "res://generated/biomes_billboards"
    var root := biomes.billboard_output_dir.strip_edges()
    if root.is_empty():
        return "res://generated/biomes_billboards"
    return root.rstrip("/")


func _rescan_filesystem() -> void:
    var filesystem := get_editor_interface().get_resource_filesystem()
    filesystem.scan()
    await filesystem.filesystem_changed


func _channel_name(channel: int) -> String:
    match channel:
        Biomes.MaskChannel.RED:
            return "Red"
        Biomes.MaskChannel.GREEN:
            return "Green"
        Biomes.MaskChannel.BLUE:
            return "Blue"
        Biomes.MaskChannel.ALPHA:
            return "Alpha"
        Biomes.MaskChannel.LUMINANCE:
            return "Luminance"
    return "Unknown"


func _get_current_mask_channel() -> int:
    if _current_biomes != null:
        return int(_current_biomes.mask_channel)
    if _current_paint_target != null:
        if _current_paint_target.has_method("get_mask_paint_channel"):
            return int(_current_paint_target.call("get_mask_paint_channel"))
        return int(_current_paint_target.get("grass_mask_channel"))
    return 0


func _set_current_mask_channel(channel: int) -> void:
    var clamped_channel := clampi(channel, 0, 4)
    if _current_biomes != null:
        _current_biomes.mask_channel = clamped_channel
        return
    if _current_paint_target != null:
        if _current_paint_target.has_method("set_mask_paint_channel"):
            _current_paint_target.call("set_mask_paint_channel", clamped_channel)
            return
        _current_paint_target.set("grass_mask_channel", clamped_channel)


func _clear_channel_in_image(image: Image, channel: int) -> void:
    for y in range(image.get_height()):
        for x in range(image.get_width()):
            var color := image.get_pixel(x, y)
            match channel:
                Biomes.MaskChannel.RED:
                    color.r = 0.0
                Biomes.MaskChannel.GREEN:
                    color.g = 0.0
                Biomes.MaskChannel.BLUE:
                    color.b = 0.0
                Biomes.MaskChannel.ALPHA:
                    color.a = 0.0
                Biomes.MaskChannel.LUMINANCE:
                    color.r = 0.0
                    color.g = 0.0
                    color.b = 0.0
            image.set_pixel(x, y, color)
