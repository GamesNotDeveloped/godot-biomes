// The biome mask areas of a Biomes layer about the camera (BiomeMask, BiomesServer's MaskSet): biome_masks holds
// one layer an area (all of one size), its red channel the density; biome_mask_rects its world X/Z corner and size.
// The including shader declares BIOME_MASKS_MAX first.
uniform int biome_mask_count = 0;
uniform vec4 biome_mask_rects[BIOME_MASKS_MAX];
uniform highp sampler2DArray biome_masks : repeat_disable;

// The density of the first mask area holding the world X/Z [param world] (BiomeMask.sample()), 0 to 1; -1 where no
// area holds it
float biome_mask_density(vec2 world) {
	for (int i = 0; i < biome_mask_count; i++) {
		vec2 uv = (world - biome_mask_rects[i].xy) / biome_mask_rects[i].zw;
		if (uv.x >= 0.0 && uv.y >= 0.0 && uv.x < 1.0 && uv.y < 1.0) {
			ivec2 size = textureSize(biome_masks, 0).xy;
			return texelFetch(biome_masks, ivec3(clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1), i), 0).r;
		}
	}
	return -1.0;
}
