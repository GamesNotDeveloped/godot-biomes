// The biome masks of a Biomes layer's areas about the camera (BiomeMask, BiomesServer's MaskSet): biome_masks holds
// one layer an area (all of one size), biome_mask_rects its world X/Z corner and size; biome_values is the bits of
// the biome values the layer grows on (Biomes.mask_values). The including shader declares BIOME_MASKS_MAX first.
uniform int biome_mask_count = 0;
uniform vec4 biome_mask_rects[BIOME_MASKS_MAX];
uniform highp sampler2DArray biome_masks : repeat_disable;
uniform int biome_values = 0;

// The pixel of the biome mask holding the world X/Z [param world] (BiomeMask.sample()): R the biome, G the density,
// B the species mix, A the height; zero where no area holds it, which is AUTO
vec4 biome_mask_at(vec2 world) {
	for (int i = 0; i < biome_mask_count; i++) {
		vec2 uv = (world - biome_mask_rects[i].xy) / biome_mask_rects[i].zw;
		if (uv.x >= 0.0 && uv.y >= 0.0 && uv.x < 1.0 && uv.y < 1.0) {
			ivec2 size = textureSize(biome_masks, 0).xy;
			return texelFetch(biome_masks, ivec3(clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1), i), 0);
		}
	}
	return vec4(0.0);
}
