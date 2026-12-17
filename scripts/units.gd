class_name Units
extends RefCounted
## The math uses meters throughout, because the published radio models do. The
## screen and the exported files use miles, feet and inches. This is the only
## place that converts between them.

const METERS_PER_MILE := 1609.344
const METERS_PER_FOOT := 0.3048


static func to_feet(meters: float) -> float:
	return meters / METERS_PER_FOOT


static func to_miles(meters: float) -> float:
	return meters / METERS_PER_MILE


## Along the ground: miles, or feet when under a tenth of a mile.
static func distance(meters: float, decimals: int = 1) -> String:
	if absf(to_miles(meters)) < 0.1:
		return feet(meters)
	return "%.*f mi" % [decimals, to_miles(meters)]


static func feet(meters: float) -> String:
	return "%d ft" % roundi(to_feet(meters))


## For things people measure with a tape: "4 ft 7 in".
static func feet_inches(meters: float) -> String:
	var inches := roundi(to_feet(meters) * 12.0)
	@warning_ignore("integer_division")
	var whole := inches / 12
	if whole == 0:
		return "%d in" % inches
	return "%d ft" % whole if inches % 12 == 0 else "%d ft %d in" % [whole, inches % 12]
