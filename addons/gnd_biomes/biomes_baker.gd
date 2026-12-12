@tool
extends RefCounted
class_name BiomesBaker
## The assets of a biome's entries baked in RAM from their source meshes, with no file and no editor: a billboard (the far
## LOD of a model, a quad of its render), the simplified models of a shadow and of a mid model (simplified(); its surfaces
## simplified_surfaces() may run on a worker thread, the nodes and resources of simplified_source() and simplified_scene() do
## not) and the far canopy's textures of a forest (canopy_tiles()). The editor's Generate buttons (plugin.gd) save what
## these make as files; a caller with no editor keeps them in memory. Renders need a rendering server: a headless run draws
## nothing.

## The display server of a run with no rendering server (DisplayServer.get_name())
const HEADLESS_DISPLAY: String = "headless"
## The billboard's render: the model fills the image up to this padding of its larger side
const BILLBOARD_PADDING: float = 1.15
## The billboard's texture a side [px]
const BILLBOARD_RESOLUTION: int = 512
## The lod distance [m] an entry's billboard is set to when it has none: the distance at which the billboard replaces the model
const BILLBOARD_LOD_DISTANCE_DEFAULT: float = 60.0

## What a simplified model is for: an entry's shadow mesh (a material casting the shadow alone) or its mid model (the
## model's own materials)
enum Simplified { SHADOW, MID }

## A model simplified (a shadow mesh, a mid model): its solid parts (trunk, branches) kept to a share
## of their triangles by Godot's meshoptimizer, its cards (leaves) to a share of them, each grown to
## cover as much - a shadow's coarser than a mid model's, seen from 25 m on; a model of fewer
## triangles gets none - it costs no more itself
const SHADOW_SOLID_SHARE: float = 0.15
const SHADOW_CARD_SHARE: float = 0.2
const MID_SOLID_SHARE: float = 0.3
const MID_CARD_SHARE: float = 0.35
const SIMPLIFIED_MIN_TRIANGLES: int = 1000
## A surface whose pieces (triangles joined by their vertices) have this many triangles on average at
## most is of cards
const CARD_TRIANGLES_MAX: int = 4
## Godot's meshoptimizer LODs of a shadow mesh's solid parts: normals merged and split at these [deg]
const SHADOW_NORMAL_MERGE_ANGLE: float = 60.0
const SHADOW_NORMAL_SPLIT_ANGLE: float = 25.0
## The alpha scissor of a card's shadow when its material says none
const SHADOW_ALPHA_SCISSOR_DEFAULT: float = 0.5

## The far canopy: the forest seen from afar. Its far texture and its roof are toned to the mean colour of the canopy's
## tile seen as the far texture is (from CANOPY_ELEVATION, no gaps): the ground the forest stands on afar and the canopy
## over it alike, the roof's gaps (from higher) its structure and not a darker forest, and the colour of many trees, not
## of a small tile's few.
## The far texture's pixels a side, the roof's as many times it
const CANOPY_RESOLUTION: int = 512
const ROOF_RESOLUTION: int = 2
## The shade between the crowns
const CANOPY_GAP_COLOR: Color = Color(0.03, 0.045, 0.025)
## The tile is the forest seen from this over the horizon [deg] - as it is seen from afar; from above the trees' crossed cards
## show their edges - from so many sides around, their mean. The roof's from higher: its crowns leant less, its clumps and
## gaps are not smeared over each other.
const CANOPY_ELEVATION: float = 30.0
const ROOF_ELEVATION: float = 60.0
const CANOPY_VIEWS: int = 8
## A mean's channel at least this, as an image is toned by it
const MEAN_MIN: float = 0.001
## The roof tile's forest: the share of its trees standing, around which clumps and gaps go, by whole waves across the tile
## (x, z) - a few, so it repeats with the tile but not by one wave
const CLUMP_DENSITY: float = 0.75
const CLUMP_AMPLITUDE: float = 1.0
const CLUMP_WAVES: Array[Vector2i] = [Vector2i(1, 2), Vector2i(3, -1), Vector2i(-2, 3), Vector2i(4, 1)]
## A tree's place in its cell of the grid, jittered within these shares of it
const JITTER_MIN: float = 0.2
const JITTER_MAX: float = 0.8
## The camera's clearance over the tallest tree and its far plane past it [m]
const CAMERA_CLEARANCE: float = 10.0
const CAMERA_NEAR: float = 0.05


## The name of the entry at [param index]'s source: its scene's or its mesh's file name, sanitized (source_of()'s name)
static func name_of(entry: BiomeScatterEntry, index: int) -> String:
    if entry.mesh_scene != null:
        return _source_name_from_resource(entry.mesh_scene, "entry_%s" % index)
    return _source_name_from_resource(entry.mesh, "entry_%s_mesh" % index)


## The source of the entry at [param index] of its biome: its scene (mesh_scene) instantiated, else its mesh in a new node:
## {root, name} (name: the file's or resource's name, sanitized), {} for an entry with no mesh
static func source_of(entry: BiomeScatterEntry, index: int) -> Dictionary:
    if entry.mesh_scene != null:
        var instance: Node = entry.mesh_scene.instantiate()
        if instance != null:
            return {
                "root": instance,
                "name": _source_name_from_resource(entry.mesh_scene, "entry_%s" % index)
            }

    if entry.mesh != null:
        var root := Node3D.new()
        var mesh_instance := MeshInstance3D.new()
        mesh_instance.mesh = entry.mesh
        root.add_child(mesh_instance)
        return {
            "root": root,
            "name": _source_name_from_resource(entry.mesh, "entry_%s_mesh" % index)
        }

    return {}


## The source of the simplified models of the entry at [param index]: {name, parts} - the model's MeshInstance3Ds
## (parts: {name, transform, surfaces: [{arrays, material}]}), their meshes' arrays copied - taken on the calling thread
## (it instantiates the entry's scene); {} for a model of fewer than SIMPLIFIED_MIN_TRIANGLES triangles, or no mesh
static func simplified_source(entry: BiomeScatterEntry, index: int) -> Dictionary:
    var source: Dictionary = source_of(entry, index)
    if source.is_empty():
        return {}
    var found: Array = []
    _collect_mesh_instances(source["root"], Transform3D.IDENTITY, found)
    var before := 0
    for item: Array in found:
        var counted: Mesh = (item[0] as MeshInstance3D).mesh
        for surface in counted.get_surface_count():
            before += (counted.surface_get_arrays(surface)[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
    if before < SIMPLIFIED_MIN_TRIANGLES:
        source["root"].free()
        return {}
    var parts: Array = []
    for item: Array in found:
        var source_instance: MeshInstance3D = item[0]
        var surfaces: Array = []
        for surface in source_instance.mesh.get_surface_count():
            surfaces.append({
                "arrays": source_instance.mesh.surface_get_arrays(surface),
                "material": source_instance.get_active_material(surface)
            })
        parts.append({"name": source_instance.name, "transform": item[1], "surfaces": surfaces})
    source["root"].free()
    return {"name": source["name"], "parts": parts}


## The surfaces of the simplified models of [param source] (simplified_source()) for [param kind]: per part, per surface,
## {arrays, cards} (_simplify_surface()). Pure data: any thread may make it
static func simplified_surfaces(source: Dictionary, kind: Simplified) -> Array:
    var surfaces: Array = []
    if source.is_empty():
        return surfaces
    for part: Dictionary in source["parts"]:
        var reduced_part: Array = []
        for surface: Dictionary in part["surfaces"]:
            reduced_part.append(_simplify_surface(surface["arrays"],
                    SHADOW_SOLID_SHARE if kind == Simplified.SHADOW else MID_SOLID_SHARE,
                    SHADOW_CARD_SHARE if kind == Simplified.SHADOW else MID_CARD_SHARE))
        surfaces.append(reduced_part)
    return surfaces


## The simplified model of [param kind] made of [param source] and its [param surfaces] (simplified_surfaces()): the parts'
## meshes, a shadow's material casting the shadow alone (_shadow_material()); null for an empty source. Creates nodes and
## resources: on the calling thread
static func simplified_scene(source: Dictionary, surfaces: Array, kind: Simplified) -> PackedScene:
    if source.is_empty():
        return null
    var model := Node3D.new()
    model.name = "%s%s" % [String(source["name"]).capitalize().replace(" ", ""), "Shadow" if kind == Simplified.SHADOW else "Mid"]
    for index: int in source["parts"].size():
        var part: Dictionary = source["parts"][index]
        var mesh := ArrayMesh.new()
        for surface: int in part["surfaces"].size():
            var reduced: Dictionary = surfaces[index][surface]
            mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, reduced["arrays"])
            var material: Material = part["surfaces"][surface]["material"]
            mesh.surface_set_material(mesh.get_surface_count() - 1,
                    _shadow_material(material, reduced["cards"]) if kind == Simplified.SHADOW else material)
        var mesh_instance := MeshInstance3D.new()
        mesh_instance.name = part["name"]
        mesh_instance.transform = part["transform"]
        mesh_instance.mesh = mesh
        model.add_child(mesh_instance)
        mesh_instance.owner = model
    var packed := PackedScene.new()
    var packed_ok: bool = packed.pack(model) == OK
    model.free()
    return packed if packed_ok else null


## The simplified model of [param kind] of the entry at [param index] (simplified_source(), simplified_surfaces(),
## simplified_scene()), on the calling thread; null for a model of fewer than SIMPLIFIED_MIN_TRIANGLES triangles, or no mesh
static func simplified(entry: BiomeScatterEntry, index: int, kind: Simplified) -> PackedScene:
    var source: Dictionary = simplified_source(entry, index)
    return simplified_scene(source, simplified_surfaces(source, kind), kind)


## The billboard of the entry at [param index]: its model rendered (billboard_image()) and set as a quad (billboard_scene())
## of its render's size, a StandardMaterial3D of the render (billboard_material()); null when it has no mesh or renders
## nothing. Awaits frames of [param host]'s tree.
static func billboard(entry: BiomeScatterEntry, index: int, resolution: int, host: Node) -> PackedScene:
    var source: Dictionary = source_of(entry, index)
    if source.is_empty():
        return null
    var render: Dictionary = await billboard_image(source["root"], resolution, host, entry.billboard_ambient)
    source["root"].free()
    if render.is_empty():
        return null
    var material: StandardMaterial3D = billboard_material(render["image"], source["name"])
    return billboard_scene(material, render["quad_size"], source["name"])


## The render of [param source_root] (a model, not yet in a tree) as an image of [param resolution] pixels a side, cropped to
## its alpha, and the quad's size in metres: {image, quad_size}, {} when the model has no bounds or draws nothing. A
## SubViewport of [param host] renders it: awaits two frames of [param host]'s tree. Lit by a key light (casting the model's
## shadow on itself), a fill light and an [param ambient] light (BiomeScatterEntry.billboard_ambient)
static func billboard_image(source_root: Node, resolution: int, host: Node, ambient: float) -> Dictionary:
    # no rendering server (a headless run): nothing is drawn, and the frame drawn that the await waits for never comes
    if DisplayServer.get_name() == HEADLESS_DISPLAY:
        return {}
    var bounds := _compute_scene_bounds(source_root)
    if not bool(bounds.get("has_bounds", false)):
        return {}

    var aabb := bounds["aabb"] as AABB
    if aabb.size == Vector3.ZERO:
        return {}

    var quad_size := Vector2(maxf(aabb.size.x, 0.01), maxf(aabb.size.y, 0.01))
    var depth := maxf(aabb.size.z, 0.01)
    var focus := Vector3(0.0, quad_size.y * 0.5, 0.0)
    var offset := Vector3(
        -(aabb.position.x + aabb.size.x * 0.5),
        -aabb.position.y,
        -(aabb.position.z + aabb.size.z * 0.5)
    )

    var viewport := SubViewport.new()
    viewport.name = "__billboard_viewport"
    viewport.size = Vector2i(resolution, resolution)
    viewport.transparent_bg = true
    viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
    viewport.msaa_3d = Viewport.MSAA_4X
    viewport.use_hdr_2d = false
    viewport.own_world_3d = true
    host.add_child(viewport)

    var scene_root := Node3D.new()
    viewport.add_child(scene_root)

    var holder := Node3D.new()
    holder.position = offset
    scene_root.add_child(holder)
    holder.add_child(source_root)

    var environment := Environment.new()
    environment.background_mode = Environment.BG_COLOR
    environment.background_color = Color(0.0, 0.0, 0.0, 0.0)
    environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
    environment.ambient_light_color = Color(1.0, 1.0, 1.0, 1.0)
    environment.ambient_light_energy = ambient

    var world_environment := WorldEnvironment.new()
    world_environment.environment = environment
    scene_root.add_child(world_environment)

    # the key light casts the crown's shadow on itself: the near model gets it of the sun, a billboard has it baked
    # (unshadowed, a far forest stood the brighter)
    var key_light := DirectionalLight3D.new()
    key_light.light_energy = 1.35
    key_light.rotation_degrees = Vector3(-42.0, -25.0, 0.0)
    key_light.shadow_enabled = true
    key_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
    scene_root.add_child(key_light)

    var fill_light := DirectionalLight3D.new()
    fill_light.light_energy = 0.6
    fill_light.rotation_degrees = Vector3(-20.0, 150.0, 0.0)
    scene_root.add_child(fill_light)

    var camera := Camera3D.new()
    camera.projection = Camera3D.PROJECTION_ORTHOGONAL
    camera.keep_aspect = Camera3D.KEEP_HEIGHT
    camera.size = maxf(quad_size.x, quad_size.y) * BILLBOARD_PADDING
    camera.near = 0.05
    camera.far = maxf(depth + quad_size.y + 20.0, 100.0)
    camera.position = Vector3(0.0, focus.y, depth + maxf(quad_size.x, quad_size.y) * 2.0 + 2.0)
    scene_root.add_child(camera)
    camera.current = true
    camera.look_at_from_position(camera.position, focus, Vector3.UP)
    key_light.directional_shadow_max_distance = camera.far

    await host.get_tree().process_frame
    await RenderingServer.frame_post_draw

    var image := viewport.get_texture().get_image()
    viewport.queue_free()
    if image == null or image.is_empty():
        return {}
    if image.is_compressed():
        image.decompress()
    if image.get_format() != Image.FORMAT_RGBA8:
        image.convert(Image.FORMAT_RGBA8)
    image.fix_alpha_edges()

    var alpha_rect := _find_image_alpha_rect(image)
    if alpha_rect.size.x <= 0 or alpha_rect.size.y <= 0:
        return {}
    var world_per_pixel := camera.size / float(resolution)
    var cropped_size := alpha_rect.size
    image = image.get_region(alpha_rect)
    return {
        "image": image,
        "quad_size": Vector2(
            maxf(float(cropped_size.x) * world_per_pixel, 0.01),
            maxf(float(cropped_size.y) * world_per_pixel, 0.01)
        )
    }


## The material of a billboard: its render as the albedo, alpha-blended, fixed on Y, two-sided. Named after the source
static func billboard_material(image: Image, source_name: String) -> StandardMaterial3D:
    var material := StandardMaterial3D.new()
    material.resource_name = "%s_billboard_material" % source_name
    material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
    material.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
    material.cull_mode = BaseMaterial3D.CULL_DISABLED
    material.roughness = 1.0
    material.metallic_specular = 0.0
    material.albedo_texture = ImageTexture.create_from_image(image)
    material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
    return material


## The billboard's scene: a quad of [param quad_size] metres with [param material], standing on its origin
static func billboard_scene(material: Material, quad_size: Vector2, source_name: String) -> PackedScene:
    var quad_mesh := QuadMesh.new()
    quad_mesh.size = quad_size
    quad_mesh.material = material

    var root := Node3D.new()
    root.name = "%sBillboard" % source_name.capitalize()

    var mesh_instance := MeshInstance3D.new()
    mesh_instance.name = "Billboard"
    mesh_instance.mesh = quad_mesh
    mesh_instance.position = Vector3(0.0, quad_size.y * 0.5, 0.0)
    root.add_child(mesh_instance)
    mesh_instance.owner = root

    var packed_scene := PackedScene.new()
    var packed_ok: bool = packed_scene.pack(root) == OK
    root.free()
    return packed_scene if packed_ok else null


## The far canopy of the biome [param layer] (a Biomes node: its entries that grow and have a model, its seed and spacing)
## seen on tiles: {far: the far texture of far_tile metres a side, roof: the canopy's roof of tile metres a side}, RGB8
## images toned to the colour of the canopy's tile (see CANOPY_RESOLUTION). {} when no entry grows. Renders in [param host]'s
## tree: awaits frames of it.
static func canopy_tiles(host: Node, layer: Biomes, tile: float, far_tile: float) -> Dictionary:
    if DisplayServer.get_name() == HEADLESS_DISPLAY:
        return {}
    var entries: Array[BiomeScatterEntry] = []
    for entry: BiomeScatterEntry in layer.entries:
        if entry and entry.probability > 0.0 and (entry.mesh_scene or entry.mesh):
            entries.append(entry)
    if entries.is_empty():
        return {}
    var colour: Image = await _canopy_mean(host, layer, entries, tile, CANOPY_RESOLUTION, CANOPY_ELEVATION, false)
    var far: Image = await _canopy_mean(host, layer, entries, far_tile, CANOPY_RESOLUTION, CANOPY_ELEVATION, false)
    var roof: Image = await _canopy_mean(host, layer, entries, tile, CANOPY_RESOLUTION * ROOF_RESOLUTION, ROOF_ELEVATION, true)
    var target: Color = _mean(colour)
    for image: Image in [far, roof]:
        var mean: Color = _mean(image)
        var toned: PackedByteArray = image.get_data()
        for byte: int in toned.size():
            toned[byte] = clampi(roundi(toned[byte] * target[byte % 3] / maxf(mean[byte % 3], MEAN_MIN)), 0, 255)
        image.set_data(image.get_width(), image.get_height(), false, Image.FORMAT_RGB8, toned)
    return {"far": far, "roof": roof}


## A tile `tile` wide of `layer`'s `entries` seen from `elevation` over the horizon [deg], the mean of CANOPY_VIEWS sides
## (_canopy_view()), `resolution` pixels a side, RGB8: a tree a cell of a grid of the layer's spacing, jittered in it, its
## entry by probability as BiomesServer picks them; with `clumps`, left out where a forest's density is low
## (_clump_density()) - its gaps and clumps, repeating with the tile
static func _canopy_mean(host: Node, layer: Biomes, entries: Array[BiomeScatterEntry], tile: float, resolution: int,
        elevation: float, clumps: bool) -> Image:
    var total: float = 0.0
    for entry: BiomeScatterEntry in entries:
        total += entry.probability
    # each entry's bounds, unscaled
    var bounds: Dictionary[BiomeScatterEntry, AABB] = {}
    for entry: BiomeScatterEntry in entries:
        var model: Node = _model(entry)
        bounds[entry] = _bounds(model, Transform3D.IDENTITY)
        model.free()
    var rng: RandomNumberGenerator = RandomNumberGenerator.new()
    rng.seed = layer.seed
    var waves: Array[Vector3] = []
    for wave: Vector2i in CLUMP_WAVES:
        waves.append(Vector3(wave.x, wave.y, rng.randf() * TAU))
    var side: int = maxi(1, roundi(tile / layer.average_spacing))
    var cell: float = tile / side
    var trees: Array[Dictionary] = []
    for tree: int in side * side:
        var at: Vector3 = Vector3((tree % side + rng.randf_range(JITTER_MIN, JITTER_MAX)) * cell - tile / 2.0, 0.0,
                (tree / side + rng.randf_range(JITTER_MIN, JITTER_MAX)) * cell - tile / 2.0)
        var pick: float = rng.randf() * total
        var keep: float = rng.randf()
        if clumps and keep > _clump_density(waves, at, tile):
            continue
        var chosen: BiomeScatterEntry = entries.back()
        for candidate: BiomeScatterEntry in entries:
            pick -= candidate.probability
            if pick <= 0.0:
                chosen = candidate
                break
        var scale: Vector3 = Vector3(rng.randf_range(chosen.scale_min.x, chosen.scale_max.x),
                rng.randf_range(chosen.scale_min.y, chosen.scale_max.y), rng.randf_range(chosen.scale_min.z, chosen.scale_max.z))
        var aabb: AABB = bounds[chosen]
        trees.append({"entry": chosen, "place": Transform3D(Basis.IDENTITY.rotated(Vector3.UP, rng.randf() * TAU).scaled(scale), at),
                "height": aabb.end.y * scale.y, "radius": maxf(aabb.size.x * scale.x, aabb.size.z * scale.z) / 2.0})
    var views: Array[Image] = []
    for view: int in CANOPY_VIEWS:
        views.append(await _canopy_view(host, trees, tile, resolution, elevation, TAU * view / CANOPY_VIEWS))
    # the views' mean, drawn over each other: the k-th at 1 / (k + 1)
    var viewport: SubViewport = SubViewport.new()
    viewport.size = Vector2i(resolution, resolution)
    viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
    host.add_child(viewport)
    for index: int in views.size():
        var layer_rect: TextureRect = TextureRect.new()
        layer_rect.texture = ImageTexture.create_from_image(views[index])
        layer_rect.size = Vector2(resolution, resolution)
        layer_rect.modulate.a = 1.0 / (index + 1)
        viewport.add_child(layer_rect)
    await host.get_tree().process_frame
    await RenderingServer.frame_post_draw
    var mean: Image = viewport.get_texture().get_image()
    viewport.queue_free()
    mean.convert(Image.FORMAT_RGB8)
    return mean


## A tile of `trees` seen from `elevation` over the horizon [deg], from the side `heading` (around Y): straight down on the
## trees leant away from it - sheared, a point's height moving it along the ground - so the ground stays where it is and the
## tile repeats; a tree is also drawn a tile away where its lean or its crown reaches over the tile's side. RGB8, the image's
## rows along +Z (the terrain's v)
static func _canopy_view(host: Node, trees: Array[Dictionary], tile: float, resolution: int, elevation: float,
        heading: float) -> Image:
    var viewport: SubViewport = SubViewport.new()
    viewport.size = Vector2i(resolution, resolution)
    viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
    viewport.msaa_3d = Viewport.MSAA_4X
    viewport.own_world_3d = true
    viewport.debug_draw = Viewport.DEBUG_DRAW_UNSHADED
    host.add_child(viewport)
    var scene_root: Node3D = Node3D.new()
    viewport.add_child(scene_root)
    var environment: Environment = Environment.new()
    environment.background_mode = Environment.BG_COLOR
    environment.background_color = CANOPY_GAP_COLOR
    var world_environment: WorldEnvironment = WorldEnvironment.new()
    world_environment.environment = environment
    scene_root.add_child(world_environment)
    var lean: Vector3 = Vector3(sin(heading), 0.0, cos(heading)) / tan(deg_to_rad(elevation))
    var shear: Transform3D = Transform3D(Basis(Vector3.RIGHT, Vector3.UP + lean, Vector3.BACK), Vector3.ZERO)
    var top: float = 0.0
    for tree: Dictionary in trees:
        var place: Transform3D = tree["place"]
        top = maxf(top, tree["height"])
        var margin: float = tree["height"] * lean.length() + tree["radius"]
        var reach: int = ceili(margin / tile) + 1
        for dz: int in range(-reach, reach + 1):
            for dx: int in range(-reach, reach + 1):
                var at: Vector3 = place.origin + Vector3(dx * tile, 0.0, dz * tile)
                if absf(at.x) > tile / 2.0 + margin or absf(at.z) > tile / 2.0 + margin:
                    continue
                var holder: Node3D = Node3D.new()
                holder.transform = Transform3D(Basis.IDENTITY, Vector3(dx * tile, 0.0, dz * tile)) * shear * place
                scene_root.add_child(holder)
                holder.add_child(_model(tree["entry"]))
    # straight down, the image's rows along +Z as the terrain's far texture lays it (its v along Z)
    var camera: Camera3D = Camera3D.new()
    camera.projection = Camera3D.PROJECTION_ORTHOGONAL
    camera.keep_aspect = Camera3D.KEEP_HEIGHT
    camera.size = tile
    camera.near = CAMERA_NEAR
    camera.far = top + 2.0 * CAMERA_CLEARANCE
    camera.position = Vector3(0.0, top + CAMERA_CLEARANCE, 0.0)
    camera.rotation = Vector3(-PI / 2.0, 0.0, 0.0)
    scene_root.add_child(camera)
    camera.current = true
    await host.get_tree().process_frame
    await RenderingServer.frame_post_draw
    var image: Image = viewport.get_texture().get_image()
    viewport.queue_free()
    image.convert(Image.FORMAT_RGB8)
    return image


## `entry`'s model, a new node
static func _model(entry: BiomeScatterEntry) -> Node:
    if entry.mesh_scene:
        return entry.mesh_scene.instantiate()
    var mesh_instance: MeshInstance3D = MeshInstance3D.new()
    mesh_instance.mesh = entry.mesh
    return mesh_instance


## The bounds of the meshes under `node` (`parent` its parent's transform)
static func _bounds(node: Node, parent: Transform3D) -> AABB:
    var local: Transform3D = parent * (node as Node3D).transform if node is Node3D else parent
    var bounds: AABB = AABB()
    var mesh_instance: MeshInstance3D = node as MeshInstance3D
    if mesh_instance and mesh_instance.mesh:
        bounds = local * mesh_instance.mesh.get_aabb()
    for child: Node in node.get_children():
        var child_bounds: AABB = _bounds(child, local)
        if child_bounds.has_volume():
            bounds = child_bounds if not bounds.has_volume() else bounds.merge(child_bounds)
    return bounds


## An RGB8 image's mean colour
static func _mean(image: Image) -> Color:
    var pixel: Image = image.duplicate() as Image
    pixel.resize(1, 1, Image.INTERPOLATE_TRILINEAR)
    return pixel.get_pixel(0, 0)


## The share of a forest's trees standing at `at` (a tile `tile` wide): around CLUMP_DENSITY, by `waves` - whole waves across
## the tile (x, z) at a phase (the third), so the clumps and gaps repeat with it
static func _clump_density(waves: Array[Vector3], at: Vector3, tile: float) -> float:
    var wave_sum: float = 0.0
    for wave: Vector3 in waves:
        wave_sum += sin(TAU * (wave.x * at.x + wave.y * at.z) / tile + wave.z)
    return CLUMP_DENSITY + CLUMP_AMPLITUDE * wave_sum / waves.size()


## The MeshInstance3Ds under [param node] with their transforms relative to it: [instance, transform]
static func _collect_mesh_instances(node: Node, parent: Transform3D, found: Array) -> void:
    for child in node.get_children():
        var local: Transform3D = parent * (child as Node3D).transform if child is Node3D else parent
        if child is MeshInstance3D and (child as MeshInstance3D).mesh:
            found.append([child, local])
        _collect_mesh_instances(child, local, found)


## A surface's arrays simplified: {arrays, cards}. Cards (_card_pieces(): many pieces of a few triangles) kept [param
## card_share] of, evenly, each grown about its middle by sqrt(1 / card_share); a solid surface to the first of Godot's
## meshoptimizer LODs within [param solid_share] of its triangles. Positions, normals, uvs kept, and tangents - a mid model
## is lit as the model is.
static func _simplify_surface(source: Array, solid_share: float, card_share: float) -> Dictionary:
    var arrays: Array = []
    arrays.resize(Mesh.ARRAY_MAX)
    var vertices: PackedVector3Array = source[Mesh.ARRAY_VERTEX]
    arrays[Mesh.ARRAY_NORMAL] = source[Mesh.ARRAY_NORMAL]
    arrays[Mesh.ARRAY_TANGENT] = source[Mesh.ARRAY_TANGENT]
    arrays[Mesh.ARRAY_TEX_UV] = source[Mesh.ARRAY_TEX_UV]
    var indices: PackedInt32Array = source[Mesh.ARRAY_INDEX]
    var triangles := indices.size() / 3
    var pieces := _card_pieces(vertices, indices)
    var cards := pieces.size() * CARD_TRIANGLES_MAX >= triangles
    var kept := PackedInt32Array()
    if cards:
        var grow := sqrt(1.0 / card_share)
        var seen := 0
        for piece: Array in pieces.values():
            seen += 1
            # evenly: a card where the running share passes a whole one
            if floori(seen * card_share) == floori((seen - 1) * card_share):
                continue
            var used := {}
            var middle := Vector3.ZERO
            for t: int in piece:
                for k in 3:
                    used[indices[t + k]] = true
            for v: int in used:
                middle += vertices[v]
            middle /= used.size()
            for v: int in used:
                vertices[v] = middle + (vertices[v] - middle) * grow
            for t: int in piece:
                kept.append(indices[t])
                kept.append(indices[t + 1])
                kept.append(indices[t + 2])
    else:
        var importer := ImporterMesh.new()
        importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, source)
        importer.generate_lods(SHADOW_NORMAL_MERGE_ANGLE, SHADOW_NORMAL_SPLIT_ANGLE, [])
        kept = indices
        for lod in importer.get_surface_lod_count(0):
            kept = importer.get_surface_lod_indices(0, lod)
            if kept.size() / 3 <= triangles * solid_share:
                break
    arrays[Mesh.ARRAY_VERTEX] = vertices
    arrays[Mesh.ARRAY_INDEX] = kept
    return {"arrays": arrays, "cards": cards}


## The pieces of a surface: its triangles (their first index) by the piece they belong to, triangles sharing a vertex being of
## one
static func _card_pieces(vertices: PackedVector3Array, indices: PackedInt32Array) -> Dictionary:
    var parent := PackedInt32Array()
    parent.resize(vertices.size())
    for v in vertices.size():
        parent[v] = v
    var find := func(f: Callable, v: int) -> int:
        while not parent[v] == v:
            parent[v] = parent[parent[v]]
            v = parent[v]
        return v
    for t in range(0, indices.size(), 3):
        var a: int = find.call(find, indices[t])
        for k in [1, 2]:
            var b: int = find.call(find, indices[t + k])
            if not a == b:
                parent[b] = a
    var pieces := {}
    for t in range(0, indices.size(), 3):
        var piece: int = find.call(find, indices[t])
        if not pieces.has(piece):
            pieces[piece] = []
        pieces[piece].append(t)
    return pieces


## A shadow mesh's material: unshaded, both sides, without wind; a card's cut out of its texture as [param source] cuts it
## (alpha_scissor_threshold of a shader, or of a BaseMaterial3D)
static func _shadow_material(source: Material, cards: bool) -> StandardMaterial3D:
    var material := StandardMaterial3D.new()
    material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
    material.cull_mode = BaseMaterial3D.CULL_DISABLED
    if not cards:
        return material
    var texture: Texture2D = null
    var threshold: Variant = null
    if source is BaseMaterial3D:
        texture = (source as BaseMaterial3D).albedo_texture
        threshold = (source as BaseMaterial3D).alpha_scissor_threshold
    elif source is ShaderMaterial:
        texture = (source as ShaderMaterial).get_shader_parameter("albedo_texture") as Texture2D
        threshold = (source as ShaderMaterial).get_shader_parameter("alpha_scissor_threshold")
    material.albedo_texture = texture
    material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
    material.alpha_scissor_threshold = float(threshold) if threshold != null else SHADOW_ALPHA_SCISSOR_DEFAULT
    return material


## The bounds of a node's meshes, as the render's camera frames them: {has_bounds, aabb}
static func _compute_scene_bounds(root: Node) -> Dictionary:
    var state := {
        "has_bounds": false,
        "min": Vector3.ZERO,
        "max": Vector3.ZERO
    }
    _append_scene_bounds(root, Transform3D.IDENTITY, state)
    if not state["has_bounds"]:
        return {"has_bounds": false}

    var min_point: Vector3 = state["min"]
    var max_point: Vector3 = state["max"]
    return {
        "has_bounds": true,
        "aabb": AABB(min_point, max_point - min_point)
    }


static func _append_scene_bounds(node: Node, parent_transform: Transform3D, state: Dictionary) -> void:
    var local_transform := parent_transform
    var node_3d := node as Node3D
    if node_3d != null:
        local_transform = parent_transform * node_3d.transform

    var mesh_instance := node as MeshInstance3D
    if mesh_instance != null and mesh_instance.mesh != null:
        var mesh_aabb := mesh_instance.mesh.get_aabb()
        for corner in _aabb_corners(mesh_aabb):
            var point := local_transform * corner
            if not state["has_bounds"]:
                state["has_bounds"] = true
                state["min"] = point
                state["max"] = point
            else:
                state["min"] = Vector3(
                    minf(state["min"].x, point.x),
                    minf(state["min"].y, point.y),
                    minf(state["min"].z, point.z)
                )
                state["max"] = Vector3(
                    maxf(state["max"].x, point.x),
                    maxf(state["max"].y, point.y),
                    maxf(state["max"].z, point.z)
                )

    for child in node.get_children():
        var child_node := child as Node
        if child_node == null:
            continue
        _append_scene_bounds(child_node, local_transform, state)


static func _aabb_corners(aabb: AABB) -> Array[Vector3]:
    var position := aabb.position
    var size := aabb.size
    return [
        position,
        position + Vector3(size.x, 0.0, 0.0),
        position + Vector3(0.0, size.y, 0.0),
        position + Vector3(0.0, 0.0, size.z),
        position + Vector3(size.x, size.y, 0.0),
        position + Vector3(size.x, 0.0, size.z),
        position + Vector3(0.0, size.y, size.z),
        position + size
    ]


static func _find_image_alpha_rect(image: Image, alpha_threshold: float = 0.01) -> Rect2i:
    var width := image.get_width()
    var height := image.get_height()
    var min_x := width
    var min_y := height
    var max_x := -1
    var max_y := -1

    for y in range(height):
        for x in range(width):
            if image.get_pixel(x, y).a <= alpha_threshold:
                continue
            min_x = mini(min_x, x)
            min_y = mini(min_y, y)
            max_x = maxi(max_x, x)
            max_y = maxi(max_y, y)

    if max_x < min_x or max_y < min_y:
        return Rect2i()
    return Rect2i(min_x, min_y, (max_x - min_x) + 1, (max_y - min_y) + 1)


static func _source_name_from_resource(resource: Resource, fallback: String) -> String:
    if resource == null:
        return sanitize_asset_name(fallback)
    if not resource.resource_path.is_empty():
        return sanitize_asset_name(resource.resource_path.get_file().get_basename())
    if not resource.resource_name.is_empty():
        return sanitize_asset_name(resource.resource_name)
    return sanitize_asset_name(fallback)


## [param value] as a name of an asset's file or folder: lower case, letters, digits, "_" and "-", "billboard" for none
static func sanitize_asset_name(value: String) -> String:
    var result := ""
    for character in value.to_lower():
        var code := character.unicode_at(0)
        var is_lower := code >= 97 and code <= 122
        var is_digit := code >= 48 and code <= 57
        if is_lower or is_digit:
            result += character
        elif character == "_" or character == "-":
            result += character
        else:
            result += "_"

    result = result.strip_edges()
    while result.contains("__"):
        result = result.replace("__", "_")
    result = result.trim_prefix("_").trim_suffix("_")
    if result.is_empty():
        return "billboard"
    return result
