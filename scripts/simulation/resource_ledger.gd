extends RefCounted
## The one rule that decides how much scrap is actually free to hand out.
##
## `resources.scrap` is the block's whole scrap figure, and `resources.ruins` reserves part
## of it for the buried wreck bodies that are still worth digging. `loose_scrap()` is scrap
## minus that reserve: what the field batch, the residents' `gather_scrap` chore and the
## refill command may spend without opening a hole in a wreck the player has not dug yet.
##
## This used to live in `ruin_resources.gd`, next to the OSM catalog. The catalog stayed (it
## is still what turns OSM footprints into `WorldSamples.ruins`), but the arithmetic moved
## here so the reducer, the executor and the authority share one definition without any of
## them loading a file about buildings.

static func loose_scrap(resources: Dictionary) -> int:
	var reserved := 0
	for remaining: Variant in resources.get("ruins", {}).values():
		reserved += int(remaining)
	return maxi(0, int(resources.get("scrap", 0)) - reserved)

## Scrap a worker may still draw: the loose figure for scrap, the plain count for anything
## else. Kept as one call so `gather_scrap` and `gather_alloy` cannot disagree about which of
## the two rules applies.
static func available(resources: Dictionary, item: String) -> int:
	return loose_scrap(resources) if item == "scrap" else int(resources.get(item, 0))
