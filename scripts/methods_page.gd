class_name MethodsPage
extends Window
## The models used, where they come from, and what they cannot do.

var _text := RichTextLabel.new()


func _init() -> void:
	title = "Methods and limitations"
	size = Vector2i(920, 700)
	visible = false
	transient = true
	close_requested.connect(hide)
	_text.bbcode_enabled = true
	_text.selection_enabled = true
	_text.set_anchors_preset(Control.PRESET_FULL_RECT)
	_text.meta_clicked.connect(func(url: Variant) -> void: OS.shell_open(str(url)))
	var back := PanelContainer.new()
	back.set_anchors_preset(Control.PRESET_FULL_RECT)
	back.add_child(UiKit.pad(_text, 18))
	add_child(back)


func open() -> void:
	_text.text = _page()
	popup_centered()


func _page() -> String:
	var check := "[table=4][cell]Path  [/cell][cell]NTIA answer  [/cell][cell]This app  [/cell][cell]Difference[/cell]"
	var worst := 0.0
	for c in ItmBridge.run_validation():
		var gap := absf(c["got"] - c["expected"])
		worst = maxf(worst, gap)
		check += "[cell]%.1f miles at %.0f MHz   [/cell][cell]%.2f dB   [/cell][cell]%.2f dB   [/cell][cell]%.3f dB[/cell]" % [Units.to_miles(c["km"] * 1000.0), c["f_mhz"], c["expected"], c["got"], gap]
	check += "[/table]\nLargest difference: %.3f dB. NTIA publishes its answers to two decimals. This check just ran on your computer." % worst

	return """[font_size=22]Results are estimates, not guarantees[/font_size]
Real-world results will differ. Use this app to compare choices (more height, better cable, another hilltop) and to learn why radios do what they do. Do not rely on it for safety. The coverage colors and the radio-vision view picture an estimated signal level; radio waves are not visible to the eye.

[font_size=18]Path loss over terrain: ITS Irregular Terrain Model (Longley-Rice)[/font_size]
The official NTIA/ITS C++ code, version 1.4, unmodified, in point-to-point mode with vertical polarization. [url=https://github.com/NTIA/itm]github.com/NTIA/itm[/url]
[b]Limits:[/b] made for 20 MHz to 20 GHz and paths of about 0.6 to 1,240 miles. It is statistical: it gives the loss not exceeded for a chosen share of time, places and situations, not the exact loss on one day.

[b]Validation against NTIA's published point-to-point examples[/b]
%s

[font_size=18]Short paths (under 0.6 mile)[/font_size]
Free-space loss (ITU-R P.525) joined to the two-ray ground-reflection model, 40 log d - 20 log(h1 h2), at their crossover distance. If a hill blocks a short path, single knife-edge diffraction (ITU-R P.526) is used when it is worse. Results blend smoothly into ITM between 0.6 and 1.2 miles. The short-path formulas have no statistics, so the confidence setting adds the margin ITM would add on a gently rolling path. [b]Limits:[/b] the peaks and dips of a real reflected signal are smoothed out.

[font_size=18]Line of sight[/font_size]
Terrain profile over an earth of 4/3 true radius. First Fresnel zone radius 72 sqrt(d1 d2 / (f (d1+d2))) feet, with distances in miles and f in GHz, and 60%% clearance needed for "Clear" (ITU-R P.530). Radio horizon 1.41 (sqrt h1 + sqrt h2) miles, with antenna heights in feet, which assumes a smooth earth. [b]Limits:[/b] trees and buildings do not count as blocking here; they appear as losses. On low, flat paths "Partial" is normal.

[font_size=18]Trees: ITU-R P.833-10[/font_size]
Aev = Am (1 - exp(-d gamma / Am)), where d is the path length below the tree tops. Mixed woodland uses the Recommendation's Table 1 for 466 MHz: 0.037 dB per foot, at most 18 dB. Light foliage: 0.030 dB per foot and 16 dB, from its remarks on leafless trees and seasonal change. Dense summer woodland: at most 26.7 dB, one quoted standard deviation (8.7 dB) higher. GMRS and 70 cm use these as they are. For 2 meters they are scaled down between the 466 MHz and 105.9 MHz columns of the same table: at 146 MHz, mixed woodland costs about 0.015 dB per foot and at most 11 dB. The 105.9 MHz measurement used horizontal polarization, so for vertical antennas in the woods this may be too kind. Trees are taken as 49 ft tall.
[b]Limits:[/b] P.833 tends to overestimate, because signals also pass over the tree tops. The app therefore uses the smaller of P.833 and knife-edge diffraction over the canopy. It works from mapped woodland areas, not from single trees.

[font_size=18]Surroundings (typical assumptions)[/font_size]
Urban: Longley's urban factor for this model, 16.5 + 15 log(f/100) - 0.19 d dB, with f in MHz and d in miles (OT Report 78-144, 1978). Suburban: the same less Hata's suburban correction (IEEE Trans. VT-29, 1980). Both fade to zero as the antenna rises to roof height (ITU-R P.2108 clutter heights); that fade is a simplification of ours. One correction is used per link. Where real land cover picks the surroundings, the loss is scaled by the share of built-up land within 1,000 ft (our simplification), because the land cover map also marks country roads as developed. Inside a building: median for a traditional building, ITU-R P.2109-2, about 11.5 dB; modern insulated buildings can be near 30 dB. Inside a vehicle: 8 dB, a typical assumption. Body loss: 3 dB for handhelds, a typical assumption, and none when the handheld is connected to a car or mast antenna. All can be edited.

[font_size=18]Radio noise (assumption)[/font_size]
Man-made noise figures from ITU-R P.372-18, Tables 1 and 2, at the noisier tenth of the time, combined with an assumed 6 dB receiver noise figure. That table stops at 250 MHz, so it covers 2 meters, but using it for 70 cm and GMRS is an extrapolation. Noise is much stronger on 2 meters: expect it to set the limit there. A noisy charger or engine nearby can be far worse.

[font_size=18]Antennas and cable[/font_size]
Each band has its own list, with typical lengths and gains. A 2 meter rubber duck is far shorter than it should be, so it is taken as -5 dBi, a typical assumption; on 70 cm and GMRS it is -2 dBi. Only antennas that send equally all the way round are offered, so there are no beams (Yagis). Pattern sin(theta)^n, with n solved so that the directivity matches the gain. The same sin^n is used as relative power in the link budget. An antenna rated below 0 dBi gets a round pattern and the shortfall counts as heat. Missing ground plane: -3 dB. Vehicle roof: pattern raised 5 degrees. Both are assumptions. [b]RF bubbles:[/b] if B is inside A's bubble, B can hear A. Bubbles that merely overlap do not mean contact. In each direction the edge is the farthest spot that hears enough signal on the "Heard on" radio, where at least half the spots closer in do too, evened out over about 12 degrees either side. Toward each other station it is moved to agree with the link table. Hills leave gaps inside a bubble, so use the coverage colors for any one spot. The edge stops at the edge of the map, and the dome's height is only for looks. The "Antenna shape" view shows the pattern alone. Cable losses are typical values near 462 MHz, carried over to other bands by the square root of frequency; check the manufacturer's datasheet.

[font_size=18]Repeaters[/font_size]
Everyone transmits on the repeater's input and listens on its output, so they hear only the repeater, never each other directly. On GMRS channels 15R to 22R those are 467 and 462 MHz. Amateur repeaters usually use inputs 0.6 MHz away on 2 meters and 5 MHz away on 70 cm. Each direction is as good as its weaker hop: station to repeater, then repeater to station. A repeater that sends with more power than a handheld can often be heard where it cannot hear you; compare "From R1" and "Into R1" in the coverage list. Both hops are worked out at the output frequency; the offset changes the loss by only about 0.1 dB. The repeater's filters (duplexer) cost 1.5 dB each way, a typical assumption. With several repeaters, each pair uses the best one; repeaters do not link to each other. [b]Limits:[/b] access tones, two repeaters interfering on one channel, and receiver overload are ignored. Use a real repeater only with its owner's permission.

[font_size=18]Link quality tiers[/font_size]
Link margin is received power minus the weakest usable signal. Strong: 20 dB or more. Usable / Good: 6 dB or more. Marginal: 0 to 6 dB. None / No contact: below 0 dB. A link's verdict uses its weaker direction. 'Only A to B' means B hears A, but A does not hear B.

[font_size=18]FCC rules[/font_size]
[b]GMRS[/b] channels: 47 CFR 95.1763. Power: [url=https://www.ecfr.gov/current/title-47/section-95.1767]47 CFR 95.1767[/url], read 2026-12-14. The rules set no separate main-channel limit for handhelds; 5 W is the usual design maximum. [b]2 meter and 70 cm[/b] need an amateur license: 144 to 148 and 420 to 450 MHz (47 CFR 97.301), at most 1,500 W (97.313), repeaters kept out of some segments (97.205), read 2026-12-17. The app stops at 10 W for handhelds and 100 W for the rest, about what ordinary radios put out. Local band plans are not checked. Every station starts at 5 W. %s

[font_size=18]Units[/font_size]
The published models are metric, so the app calculates in meters and converts for the screen and exported files. Formulas above are rewritten for miles and feet. Ground conductivity stays in S/m, the only unit in common use.

[font_size=18]What is not modeled[/font_size]
Multipath fading in detail, rain, individual buildings, interference from other users, repeater timing, CTCSS/DCS tones, antenna mismatch (SWR), and weather ducting. Terrain between elevation samples is unknown.

[font_size=18]Data credits[/font_size]
Elevation: USGS 3D Elevation Program, 1 arc-second, courtesy of the U.S. Geological Survey. Land cover: National Land Cover Database 2021, USGS / MRLC. County border: U.S. Census Bureau TIGERweb. ITM: NTIA Institute for Telecommunication Sciences. Engine: Godot.
""" % [check, Regulations.note(Regulations.Band.BAND_GMRS)]
