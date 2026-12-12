// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.
// Terrain3D's extras/particle_example, growing only on the textures of
// allowed_ids (the terrain's texture ids) instead of everywhere but id 0, read as
// Biomes.terrain_texture_at() reads them (autoshader_mode, use_overlay).

// This is an example particle shader designed to procedurally place
// particles like grass, small rocks, and other ground effects, on the terrain
// surface by reading the Terrain3D data maps. It works in tandem with the
// provided GDScript.

shader_type particles;
render_mode disable_velocity, disable_force;

group_uniforms options;
uniform sampler2D main_noise;
uniform float main_noise_scale = 0.01;
uniform vec3 position_offset = vec3(0.);
uniform bool align_to_normal = true;
uniform float normal_strength : hint_range(0.01, 1.0, 0.01) = 0.3;
uniform bool random_rotation = true;
uniform float random_spacing : hint_range(0.0, 1.0, 0.01) = 0.5;
uniform float random_offset : hint_range(0.0, 1.0, 0.001) = 0.0;
uniform vec3 min_scale = vec3(1.0);
uniform vec3 max_scale = vec3(1.0);

group_uniforms wind;
uniform float noise_scale = 0.0041;
uniform float wind_speed = 0.025;
uniform float wind_strength : hint_range(0.0, 1.0, 0.01) = 1.0;
uniform float wind_dithering = 4.0;
uniform vec2 wind_direction = vec2(1.0,1.0);

group_uniforms shapeing;
uniform float clod_scale_boost = 3.0;
uniform float clod_min_threshold : hint_range(0.0, 1.0, 0.001) = 0.2;
uniform float clod_max_threshold : hint_range(0.0, 1.0, 0.001) = 0.5;
uniform float patch_min_threshold : hint_range(0.0, 1.0, 0.001) = 0.025;
uniform float patch_max_threshold : hint_range(0.0, 1.0, 0.001) = 0.2;

group_uniforms filtering;
// a bit per texture id the instances grow on
uniform uint allowed_ids = 1u;
// where the terrain's autoshader is on: 0 nothing grows, 1 as on the painted texture, 2 as on the
// texture the autoshader shows by the slope (Biomes.TerrainAutoshader)
uniform uint autoshader_mode = 2u;
// where a second texture is blended over the base one over half, that one counts
uniform bool use_overlay = true;
// where the mask areas alone grow the blades: a blade with no area grows nothing (Biomes.mask_areas_only)
uniform bool mask_areas_only = false;
uniform float condition_dither_range : hint_range(0.0, 1.0, 0.01) = 0.15;
uniform float surface_slope_min : hint_range(0.0, 1.0, 0.01) = 0.87;
uniform float distance_fade_ammount : hint_range(0.0, 1.0, 0.01) = 0.5;

// The biome masks the grass grows by (biome_mask.gdshaderinc)
const int BIOME_MASKS_MAX = 16;
#include "../biome_mask.gdshaderinc"

group_uniforms private;
uniform float max_dist = 1.;
uniform vec3 camera_position = vec3(0.);
uniform uint instance_rows = 1;
// The level of the grass's density this grid grows (BiomesServer.GrassLevel): the first of the cell's blades it grows
// and how many, and how far from the camera its first blade reaches and its last - each blade between, the more blades
// before it the nearer (blade_reach())
uniform uint first_blade = 0u;
uniform uint level_blades = 1u;
uniform float level_reach = 1.0;
uniform float level_inner = 1.0;
uniform float instance_spacing = 0.5;
uniform uint _background_mode = 0u;
// the terrain material's autoshader (terrain_particles.gd)
uniform bool _auto_shader = false;
uniform float _auto_slope = 1.0;
uniform float _auto_height_reduction = 0.1;
uniform int _auto_base_texture = 0;
uniform int _auto_overlay_texture = 1;
uniform float _vertex_spacing = 1.0;
uniform float _vertex_density = 1.0; // = 1/_vertex_spacing
uniform float _region_size = 1024.0;
uniform float _region_texel_size = 0.0009765625; // = 1/REGION_SIZE
uniform int _region_map_size = 32;
uniform int _region_map[1024];
// The region location at the centre of the region map (Terrain3DData.get_region_map_origin())
uniform ivec2 _region_map_origin = ivec2(0);
uniform vec2 _region_locations[1024];
uniform highp sampler2DArray _height_maps : repeat_disable;
uniform highp sampler2DArray _control_maps : repeat_disable;
uniform highp sampler2DArray _color_maps : repeat_disable;

// Defined Constants
#define SKIP_PASS 0
#define VERTEX_PASS 1
#define FRAGMENT_PASS 2

// Takes in world space XZ (UV) coordinates & search depth (only applicable for background mode none)
// Returns ivec3 with:
// XY: (0 to _region_size - 1) coordinates within a region
// Z: layer index used for texturearrays, -1 if not in a region
ivec3 get_index_coord(const vec2 uv, const int search) {
	vec2 r_uv = round(uv);
	vec2 o_uv = mod(r_uv,_region_size);
	ivec2 pos;
	int bounds, layer_index = -1;
	for (int i = -1; i < 0; i++) {
		if ((layer_index == -1 && _background_mode == 0u) || i < 0) {
			r_uv -= i == -1 ? vec2(0.0) : vec2(float(o_uv.x <= o_uv.y), float(o_uv.y <= o_uv.x));
			pos = ivec2(floor((r_uv) * _region_texel_size)) - _region_map_origin + (_region_map_size / 2);
			bounds = int(uint(pos.x | pos.y) < uint(_region_map_size));
			layer_index = (_region_map[ pos.y * _region_map_size + pos.x ] * bounds - 1);
		}
	}
	return ivec3(ivec2(mod(r_uv,_region_size)), layer_index);
}

#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	#define fma(a, b, c) ((a) * (b) + (c))
#endif
float random(vec2 v) {
	return fract(1e4 * sin(fma(17.0, v.x, v.y * 0.1)) * (0.1 + abs(sin(fma(v.y, 13.0, v.x)))));
}

// The ground's normal under a blade, packed into one float of its CUSTOM (g): its x and z each GROUND_NORMAL_STEPS
// steps of [-1, 1], x times GROUND_NORMAL_BASE plus z - an integer under 2^24, exact in a float; y the rest of the unit
// length (the ground faces up). A blade's shader unpacks it (INSTANCE_CUSTOM.g) to light the blade as its ground
const float GROUND_NORMAL_STEPS = 4095.0;
const float GROUND_NORMAL_BASE = 4096.0;
float ground_normal_packed(vec3 normal) {
	vec2 steps = round((normal.xz * 0.5 + 0.5) * GROUND_NORMAL_STEPS);
	return steps.x * GROUND_NORMAL_BASE + steps.y;
}

mat3 rotation_matrix(vec3 axis, float angle) {
	float c = cos(angle);
	float s = sin(angle);
	float t = 1.0 - c;
	vec3 n = normalize(axis);
	float x = n.x;
	float y = n.y;
	float z = n.z;

	return mat3(
		vec3(t * x * x + c, t * x * y - z * s, t * x * z + y * s),
		vec3(t * x * y + z * s, t * y * y + c, t * y * z - x * s),
		vec3(t * x * z - y * s, t * y * z + x * s, t * z * z + c));
}

mat3 align_to_vector(vec3 normal) {
	vec3 up = vec3(0.0, 1.0, 0.0);
	if (abs(dot(normal, up)) > 0.9999) { // Avoid singularity
		up = vec3(1.0, 0.0, 0.0);
	}
	vec3 tangent = normalize(cross(up, normal));
	vec3 bitangent = normalize(cross(tangent, normal));
	return mat3(tangent, normal, bitangent);
}

// The blade as far as it is from the camera: wider and lower farther off, none beyond max_dist. Done at
// every process step, not at start(): a cell of the grid is restarted only as it moves to another place
// of the window about the camera, not as the camera moves. placed: the blade's place and its height
// scale, shaped: its orientation's x and z (a unit vector) and its width and depth scales - start()'s.
// The share of a blade's reach over whose end it shrinks to none, and the least share of its size it is drawn with
// (shape_by_distance())
const float BLADE_FADE = 0.25;
const float BLADE_LEAST = 0.001;

// How far from the camera, along the ground, the blade [param index] of the level grows: level_reach for its first,
// level_inner for its last, between them as the count of the blades before it grows - the density falls off with the
// distance as the blades end one by one, the next level's going on where this one's last ends: no ring is seen
float blade_reach(uint index) {
	float blade = float(index + first_blade + 1u);
	float first = float(first_blade + 1u);
	float last = float(first_blade + level_blades);
	return level_reach * pow(level_inner / level_reach, log(blade / first) / log(max(last / first, 1.0001)));
}

void shape_by_distance(inout mat4 transform, inout vec4 custom, vec4 placed, vec4 shaped, uint index) {
	float dist = length(camera_position - placed.xyz);
	// the blade ends at its reach - along the ground, as its level's window of cells reaches: a camera high over the
	// blades does not thin the ones under it
	float reach = blade_reach(index);
	float along = length(camera_position.xz - placed.xz);
	// a blade of no size (a patch's gap), filtered out by start() (its place not a number), beyond the distance or
	// its reach: drawn as a degenerate triangle, its columns kept - a column scaled to nothing has no direction to
	// keep, and the blade would never come back
	if (placed.w <= 0.0 || !(dist <= max_dist) || !(along < reach)) {
		transform[3].xyz = vec3(100000.0, 0. / 0., 100000.0);
		return;
	}
	float width = 1.0 + 3.0 * smoothstep(0., max_dist, dist);
	// never quite none (+ BLADE_LEAST), for the same reason
	float fade = 1.0 - smoothstep(max_dist * distance_fade_ammount, max_dist + 0.0001, dist) + BLADE_LEAST;
	fade *= 1.0 - smoothstep(reach * (1.0 - BLADE_FADE), reach, along) + BLADE_LEAST;
	vec3 scale = vec3(shaped.z * width, placed.w, shaped.w * width);
	vec3 offset = position_offset * scale * fade;
	if (align_to_normal) {
		vec3 orientation = vec3(shaped.x, sqrt(max(1.0 - dot(shaped.xy, shaped.xy), 0.0)), shaped.y);
		offset = align_to_vector(orientation) * offset;
	}
	// the columns keep their directions (the rotation and the alignment), their lengths the scales
	transform[0].xyz = normalize(transform[0].xyz) * scale.x;
	transform[1].xyz = normalize(transform[1].xyz) * scale.y * fade;
	transform[2].xyz = normalize(transform[2].xyz) * scale.z;
	transform[3].xyz = placed.xyz + offset;
	// the height scale pre-rotation
	custom.a = scale.y * fade;
}

// The cell of the grid a blade stands on: instance_rows x instance_rows (a power of two). The cells are taken in a
// bit-reversed Morton order, so the first 4^n blades are an even lattice over the whole cell - a level of the density
// (BiomesServer.GrassLevel, its blades from first_blade on) keeps its spread, and all the levels together are the
// same set of places as the full grid.
vec3 blade_cell(uint index) {
	uint bits = uint(findMSB(instance_rows));
	uint reversed = 0u;
	for (uint i = 0u; i < 2u * bits; i++) {
		reversed |= ((index >> i) & 1u) << (2u * bits - 1u - i);
	}
	uint x = 0u;
	uint z = 0u;
	for (uint i = 0u; i < bits; i++) {
		x |= ((reversed >> (2u * i)) & 1u) << i;
		z |= ((reversed >> (2u * i + 1u)) & 1u) << i;
	}
	return vec3(float(x), 0.0, float(z));
}

void start() {
	// Create centered a grid
	vec3 pos = blade_cell(INDEX + first_blade) - float(instance_rows >> 1u);

	// Apply spcaing
	pos *= instance_spacing;
	// Move the grid to the emitter, snapping is handled CPU side
	pos.xz += EMISSION_TRANSFORM[3].xz;

	// Create random values per-instance from the position alone, offset by random_offset: the grid
	// is restarted as it follows the camera, and a particle's own RANDOM_SEED would shuffle it every time
	// (BiomesServer cannot fix the particles' seed - RenderingServer does not bind it)
	float seed = random_offset;
	vec3 r = fract(vec3(random(pos.xz), random(pos.xz + vec2(0.5)), random(pos.xz - vec2(0.5))) + seed);
	// Randomize instance spacing
	pos.x += ((r.x * 2.0) - 1.0) * random_spacing * instance_spacing;
	pos.z += ((r.z * 2.0) - 1.0) * random_spacing * instance_spacing;

	// a mask area decides where it holds the blade: its density, 0 growing nothing
	float area_density = biome_mask_density(pos.xz);
	bool masked = area_density >= 0.0;

	// Lookup offsets, ID and blend weight
	const vec3 offsets = vec3(0, 1, 2);
	vec2 index_id = floor(pos.xz * _vertex_density);
	vec2 weight = fract(pos.xz * _vertex_density);
	vec2 invert = 1.0 - weight;
	vec4 weights = vec4(
		invert.x * weight.y, // 0
		weight.x * weight.y, // 1
		weight.x * invert.y, // 2
		invert.x * invert.y  // 3
	);

	ivec3 index[4];
	// Map lookups
	index[0] = get_index_coord(index_id + offsets.xy, VERTEX_PASS);
	index[1] = get_index_coord(index_id + offsets.yy, VERTEX_PASS);
	index[2] = get_index_coord(index_id + offsets.yx, VERTEX_PASS);
	index[3] = get_index_coord(index_id + offsets.xx, VERTEX_PASS);

	highp float h[8];
	h[0] = texelFetch(_height_maps, index[0], 0).r; // 0 (0,1)
	h[1] = texelFetch(_height_maps, index[1], 0).r; // 1 (1,1)
	h[2] = texelFetch(_height_maps, index[2], 0).r; // 2 (1,0)
	h[3] = texelFetch(_height_maps, index[3], 0).r; // 3 (0,0)
	h[4] = texelFetch(_height_maps, get_index_coord(index_id + offsets.yz, VERTEX_PASS), 0).r; // 4 (1,2)
	h[5] = texelFetch(_height_maps, get_index_coord(index_id + offsets.zy, VERTEX_PASS), 0).r; // 5 (2,1)
	h[6] = texelFetch(_height_maps, get_index_coord(index_id + offsets.zx, VERTEX_PASS), 0).r; // 6 (2,0)
	h[7] = texelFetch(_height_maps, get_index_coord(index_id + offsets.xz, VERTEX_PASS), 0).r; // 7 (0,2)
	vec3 index_normal[4];
	index_normal[0] = vec3(h[0] - h[1], _vertex_spacing, h[0] - h[7]);
	index_normal[1] = vec3(h[1] - h[5], _vertex_spacing, h[1] - h[4]);
	index_normal[2] = vec3(h[2] - h[6], _vertex_spacing, h[2] - h[1]);
	index_normal[3] = vec3(h[3] - h[2], _vertex_spacing, h[3] - h[0]);
	vec3 w_normal = normalize(
		index_normal[0] * weights[0] +
		index_normal[1] * weights[1] +
		index_normal[2] * weights[2] +
		index_normal[3] * weights[3]);

	// Set the height according to the heightmap data
	pos.y =
		h[0] * weights[0] +
		h[1] * weights[1] +
		h[2] * weights[2] +
		h[3] * weights[3] ;

	// Offset, Rotation, Alignment.
	TRANSFORM = mat4(1.0);
	vec3 orientation = vec3(0., 1., 0.);

	vec2 uv = (pos.xz) * main_noise_scale;
	float noise = textureLod(main_noise, uv, 0.0).r;
	float clods = smoothstep(clod_min_threshold, clod_max_threshold, noise) * clod_scale_boost;
	float patch = smoothstep(patch_min_threshold, patch_max_threshold, noise);

	// Calculate scale - widened and faded by the distance in shape_by_distance()
	vec3 ratio = r;
	vec3 scale = vec3(
		mix(min_scale.x, max_scale.x, ratio.x),
		mix(min_scale.y, max_scale.y, ratio.y) + clods,
		mix(min_scale.z, max_scale.z, ratio.z)) * patch;

	// Apply normal orientation
	if (align_to_normal) {
		orientation = mix(orientation, w_normal, normal_strength);
		TRANSFORM = mat4(align_to_vector(orientation));
	}

	// Apply rotation around orientation
	if (random_rotation) {
		mat3 rotation = rotation_matrix(orientation, r.x * TAU);
		TRANSFORM = mat4(rotation) * TRANSFORM;
	}

	// Filtering - Causes some particles to be rendered as degenerate triangles
	// via 0./0. - Particles filtered this way are still processed by the GPU.
	// For compatibility it seems we must shift as well.
	// Surface slope filtering
	if (surface_slope_min > w_normal.y + (r.y - 0.5) * condition_dither_range) {
		pos.y = 0. / 0.;
		pos.xz = vec2(100000.0);
	}

	// Read color map
	highp vec4 c[4];
	#define COLOR_MAP vec4(1., 1., 1., 0.5)
	c[0] = index[0].z >= 0 ? texelFetch(_color_maps, index[0], 0) : COLOR_MAP; // 0 (0,1)
	c[1] = index[1].z >= 0 ? texelFetch(_color_maps, index[1], 0) : COLOR_MAP; // 1 (1,1)
	c[2] = index[2].z >= 0 ? texelFetch(_color_maps, index[2], 0) : COLOR_MAP; // 2 (1,0)
	c[3] = index[3].z >= 0 ? texelFetch(_color_maps, index[3], 0) : COLOR_MAP; // 3 (0,0)
	vec4 color_map =
		c[0] * weights[0] +
		c[1] * weights[1] +
		c[2] * weights[2] +
		c[3] * weights[3] ;

	COLOR = color_map;

	// Read control map
	uint control = floatBitsToUint(texelFetch(_control_maps, index[3], 0).r);
	bool auto = bool(control & 0x1u);
	int base = int(control >>27u & 0x1Fu);
	int over = int(control >> 22u & 0x1Fu);
	float blend = float(control >> 14u & 0xFFu) * 0.003921568627450; // 1. / 255.

	// The autoshader shows its own textures by the slope (Terrain3D's lightweight.gdshader:258)
	if (auto && autoshader_mode == 2u && _auto_shader) {
		base = _auto_base_texture;
		over = _auto_overlay_texture;
		blend = clamp(fma(_auto_slope * 2.0, (w_normal.y - 1.0), 1.0)
			- _auto_height_reduction * 0.01 * pos.y, 0.0, 1.0);
	}
	// Only on the allowed textures: the base one, or the overlay where it is blended over the base - a masked blade
	// grows where its density keeps it, the textures not asked; an unmasked one only where mask_areas_only is off
	int id = use_overlay && blend + (r.y - 0.5) * condition_dither_range >= 0.5 ? over : base;
	bool filtered = masked ? area_density < r.z : mask_areas_only || (auto && autoshader_mode == 0u) || (allowed_ids & (1u << uint(id))) == 0u;
	if (filtered) {
		pos.y = 0. / 0.;
		pos.xz = vec2(100000.0);
	}

	// The blade as start() places it, shaped by the distance at every step (shape_by_distance()): the
	// alignment's normal is not of unit length, the height carries it as the alignment's column does
	USERDATA1 = vec4(pos, scale.y * length(orientation));
	vec3 unit_orientation = normalize(orientation);
	USERDATA2 = vec4(unit_orientation.x, unit_orientation.z, scale.x, scale.z);

	// A fixed random value (r), and the ground's normal (g, ground_normal_packed()) - a blade's shader reads them as
	// INSTANCE_CUSTOM; b is the wind's, a the height's (shape_by_distance())
	CUSTOM.r = r.r;
	CUSTOM.g = ground_normal_packed(w_normal);
	shape_by_distance(TRANSFORM, CUSTOM, USERDATA1, USERDATA2, INDEX);
}

void process() {
	shape_by_distance(TRANSFORM, CUSTOM, USERDATA1, USERDATA2, INDEX);
	// Extract world space UV from Transform Matrix
	vec2 uv = (TRANSFORM[3].xz + vec2(CUSTOM.r, random(vec2(CUSTOM.r))) * wind_dithering) * noise_scale;
	// Scaled wind noise, updated per instance, at process FPS. Passed to Vertex()
	CUSTOM[2] = textureLod(main_noise, uv + TIME * wind_speed * normalize(wind_direction), 0.0).r * wind_strength;
}
