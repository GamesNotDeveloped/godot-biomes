@tool
class_name BiomeMask
extends RefCounted
## The masks of a Biomes node's areas (Biomes.mask_area_set()): a mask area is an RGBA8 image over a square of the
## node's local X/Z. Its column runs along +X from the square's corner, its row along +Z. Per pixel: R is the biome
## the pixel grows (AUTO: none - the ground decides, as with no mask; any other value is a bit of Biomes.mask_values),
## G the density (the chance an instance is kept), B the species mix (the entries' mix_place), A the height (between
## an entry's scale_min and scale_max). Pure functions: the worker threads read the areas, so an image handed to a
## node is never changed afterwards.

## The R value of a pixel the ground decides (no mask there)
const AUTO: int = 0
## A channel's value in the image: 0 to 255, here 0 to 1
const CHANNEL_MAX: float = 255.0


## The pixel of the mask [param areas] (Biomes' mask_areas: {rect: Rect2, image: Image}) at [param point] (the node's local
## X/Z) - the first area holding the point; where no area does, the ground's (AUTO's pixel, all zero)
static func sample(areas: Array[Dictionary], point: Vector2) -> Color:
    for area: Dictionary in areas:
        var rect: Rect2 = area["rect"]
        if not rect.has_point(point):
            continue
        var image: Image = area["image"]
        var column: int = clampi(floori((point.x - rect.position.x) / rect.size.x * image.get_width()), 0, image.get_width() - 1)
        var row: int = clampi(floori((point.y - rect.position.y) / rect.size.y * image.get_height()), 0, image.get_height() - 1)
        return image.get_pixel(column, row)
    return Color(0.0, 0.0, 0.0, 0.0)


## The biome value of [param pixel] (its R channel): AUTO where the ground decides
static func biome_of(pixel: Color) -> int:
    return roundi(pixel.r * CHANNEL_MAX)
