@tool
class_name BiomeMask
extends RefCounted
## The mask areas of a Biomes node (Biomes.mask_area_set()): a mask area is one biome's density image over a square of
## the node's local X/Z - 8-bit grayscale (Image.FORMAT_L8), its value the density: the chance an instance grows on the
## pixel, 0 nothing grows. Its column runs along +X from the square's corner, its row along +Z. Where no area holds a
## point, the ground decides (or nothing grows, Biomes.mask_areas_only). Pure functions: the worker threads read the
## areas, so an image handed to a node is never changed afterwards.


## The density of the pixel of the mask [param areas] (Biomes' mask_areas: {rect: Rect2, image: Image}) at [param point]
## (the node's local X/Z) - the first area holding the point: 0 to 1; -1 where no area holds it
static func sample(areas: Array[Dictionary], point: Vector2) -> float:
    for area: Dictionary in areas:
        var rect: Rect2 = area["rect"]
        if not rect.has_point(point):
            continue
        var image: Image = area["image"]
        var column: int = clampi(floori((point.x - rect.position.x) / rect.size.x * image.get_width()), 0, image.get_width() - 1)
        var row: int = clampi(floori((point.y - rect.position.y) / rect.size.y * image.get_height()), 0, image.get_height() - 1)
        return image.get_pixel(column, row).r
    return -1.0
