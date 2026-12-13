# Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.
#
# Terrain3D's extras/particle_example, as a kind of biome: blades - grass, grain - growing on the
# textures of its terrain ticked in terrain_textures, read as a Biomes reads them. The node describes
# it; BiomesServer grows it (a grid of GPU particles following the camera) - every change of the
# settings is handed to the server (get_config()). How its ground looks from afar is the terrain's.

@tool
class_name BiomesGrass
extends Node3D


#region settings
## Auto set if attached as a child of a Terrain3D node
@export var terrain: Terrain3D:
	set(value):
		terrain = value
		notify_property_list_changed()
		if _rid.is_valid():
			BiomesServer.grass_set_terrain(_rid, terrain)


## the terrain's textures the instances grow on, ticked by name (a bit per
## texture id, the shader's allowed_ids)
@export_custom(PROPERTY_HINT_FLAGS, "") var terrain_textures: int = 1:
	set(value):
		terrain_textures = value
		_queue_configure()

## Only the mask areas grow the blades: a blade with no mask area grows nothing, and the
## terrain's texture is not asked for it. Off: where no area decides, the ground's texture decides, as before.
@export var mask_areas_only: bool = false:
	set(value):
		mask_areas_only = value
		_queue_configure()

## what counts where the terrain's autoshader is on (Biomes.TerrainAutoshader)
@export var terrain_autoshader: Biomes.TerrainAutoshader = Biomes.TerrainAutoshader.AUTOSHADER_TEXTURE:
	set(value):
		terrain_autoshader = value
		_queue_configure()

## where a second texture is blended over the base one over half, that one counts
@export var terrain_overlay: bool = true:
	set(value):
		terrain_overlay = value
		_queue_configure()


## Distance between instances
@export_range(0.125, 2.0, 0.015625) var instance_spacing: float = 0.5:
	set(value):
		instance_spacing = clamp(round(value * 64.0) * 0.015625, 0.125, 2.0)
		rows = maxi(int(cell_width / instance_spacing), 1)
		amount = rows * rows
		_queue_configure()


## Width of an individual cell of the grid
@export_range(8.0, 256.0, 1.0) var cell_width: float = 32.0:
	set(value):
		cell_width = clamp(value, 8.0, 256.0)
		rows = maxi(int(cell_width / instance_spacing), 1)
		amount = rows * rows
		min_draw_distance = 1.0
		_queue_configure()


## Grid width. Must be odd. 
## Higher values cull slightly better, draw further out.
@export_range(1, 15, 2) var grid_width: int = 9:
	set(value):
		grid_width = value
		particle_count = 1
		min_draw_distance = 1.0
		_queue_configure()


@export_storage var rows: int = 1

@export_storage var amount: int = 1:
	set(value):
		amount = value
		particle_count = value
		_queue_configure()


## How far from the camera the blades thin out, in cells: they end one by one with the distance, a quarter of them left
## at each ring's and as many on to the grid's edge (BiomesServer's levels of the density, each a window of its ring).
## Empty: the full grid everywhere.
@export var thinning_rings: PackedInt32Array = PackedInt32Array([2, 4]):
	set(value):
		thinning_rings = value
		_queue_configure()


@export_range(1, 256, 1) var process_fixed_fps: int = 30:
	set(value):
		process_fixed_fps = maxi(value, 1)
		_queue_configure()


## Access to process material parameters
@export var process_material: ShaderMaterial:
	set(value):
		process_material = value
		_queue_configure()

## The mesh that each particle will render
@export var mesh: Mesh:
	set(value):
		mesh = value
		_queue_configure()

## The blades' shadow, none by default: a field of blades would be drawn again in every shadow pass of the sun
@export var shadow_mode: GeometryInstance3D.ShadowCastingSetting = (
		GeometryInstance3D.ShadowCastingSetting.SHADOW_CASTING_SETTING_OFF):
	set(value):
		shadow_mode = value
		_queue_configure()


## Override material for the particle mesh
@export_custom(
	PROPERTY_HINT_RESOURCE_TYPE,
	"BaseMaterial3D,ShaderMaterial") var mesh_material_override: Material:
	set(value):
		mesh_material_override = value
		_queue_configure()


@export_group("Info")
## The minimum distance that particles will be drawn upto
## If using fade out effects like pixel alpha this is the limit to use.
@export var min_draw_distance: float = 1.0:
	set(value):
		min_draw_distance = float(cell_width * grid_width) * 0.5


## Displays current total particle count based on Cell Width and Instance Spacing
@export var particle_count: int = 1:
	set(value):
		particle_count = amount * grid_width * grid_width

#endregion

## The grass in BiomesServer while the node is in the tree
var _rid: RID
var _configure_queued: bool = false
## The mask areas by the caller's key: {rect: Rect2 (world X/Z), image: Image}
var _mask_areas: Dictionary[int, Dictionary] = {}


## the terrain's textures by name for terrain_textures
func _validate_property(property: Dictionary) -> void:
	if not property.name == "terrain_textures":
		return
	var names: PackedStringArray = []
	if terrain and terrain.assets:
		for texture: Terrain3DTextureAsset in terrain.assets.get_texture_list():
			if texture:
				names.append("%s:%d" % [texture.name, 1 << texture.id])
	property.hint = PROPERTY_HINT_FLAGS
	property.hint_string = ",".join(names)


func _init() -> void:
	# the grid the defaults describe: rows, amount and the draw distance are computed by the setters, which
	# a node made by code (not read from a scene, which stores them) never runs
	self.instance_spacing = instance_spacing
	self.cell_width = cell_width
	self.grid_width = grid_width


func _ready() -> void:
	if not terrain:
		var parent: Node = get_parent()
		if parent is Terrain3D:
			terrain = parent


func _enter_tree() -> void:
	_rid = BiomesServer.grass_create()
	BiomesServer.grass_set_scenario(_rid, get_world_3d().scenario)
	BiomesServer.grass_configure(_rid, get_config())
	BiomesServer.grass_set_terrain(_rid, terrain)
	BiomesServer.grass_set_visible(_rid, is_visible_in_tree())


func _exit_tree() -> void:
	BiomesServer.grass_free(_rid)
	_rid = RID()


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_WORLD and _rid.is_valid():
		BiomesServer.grass_set_scenario(_rid, get_world_3d().scenario)
	if what == NOTIFICATION_VISIBILITY_CHANGED and _rid.is_valid():
		BiomesServer.grass_set_visible(_rid, is_visible_in_tree())


## The node's settings as BiomesServer grows them
func get_config() -> Dictionary:
	return {
		"terrain_textures": terrain_textures,
		"mask_areas_only": mask_areas_only,
		"mask_areas": _mask_areas_list(),
		"terrain_autoshader": terrain_autoshader,
		"terrain_overlay": terrain_overlay,
		"instance_spacing": instance_spacing,
		"cell_width": cell_width,
		"grid_width": grid_width,
		"rows": rows,
		"amount": amount,
		"thinning_rings": thinning_rings,
		"process_fixed_fps": process_fixed_fps,
		"process_material": process_material,
		"mesh": mesh,
		"shadow_mode": shadow_mode,
		"mesh_material_override": mesh_material_override,
		"min_draw_distance": float(cell_width * grid_width) * 0.5,
	}


## The mask of the area [param area_id] (any key the caller keeps) set, as Biomes.mask_area_set(): the blades grow by it
## where it lies: its density. The grass is drawn in the world's frame, so the rect is world X/Z (its node's transform is not
## used). The image is handed over: the caller does not change it afterwards.
func mask_area_set(area_id: int, image: Image, origin: Vector2, size: Vector2) -> void:
	_mask_areas[area_id] = {"rect": Rect2(origin, size), "image": image}
	if _rid.is_valid():
		BiomesServer.grass_set_mask_areas(_rid, _mask_areas_list())


## The mask of the area [param area_id] removed
func mask_area_erase(area_id: int) -> void:
	_mask_areas.erase(area_id)
	if _rid.is_valid():
		BiomesServer.grass_set_mask_areas(_rid, _mask_areas_list())


## The blades under [param area] (global) grow again: the terrain changed there - its heights or its painting - or
## a mask area of it did. The blades are placed once when their cell is restarted, so the cells the area meets
## grow again and the others keep their blades. The caller tells it once a stroke, as Biomes.regrow_area()
func regrow_area(area: AABB) -> void:
	if _rid.is_valid():
		BiomesServer.grass_regrow_area(_rid, area)


## The mask areas its shaders read now, and its levels of the density (BiomesServer.grass_get_statistics()); {} while it
## is not in the tree
func get_statistics() -> Dictionary:
	return BiomesServer.grass_get_statistics(_rid) if _rid.is_valid() else {}


## The mask areas as BiomeMask reads them (a copy of the list: the worker threads read it)
func _mask_areas_list() -> Array[Dictionary]:
	var areas: Array[Dictionary] = []
	areas.assign(_mask_areas.values())
	return areas


## A change of the settings reaches the server once, at the end of the frame
func _queue_configure() -> void:
	if not _rid.is_valid() or _configure_queued:
		return
	_configure_queued = true
	_configure.call_deferred()


func _configure() -> void:
	_configure_queued = false
	if _rid.is_valid():
		BiomesServer.grass_configure(_rid, get_config())
