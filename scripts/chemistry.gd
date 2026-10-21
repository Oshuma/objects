class_name Chemistry
extends RefCounted
## Periodic table, formula parsing, electron shells and schematic molecule layout.

const MAX_ATOMS := 90

# Symbol:Name:mass number of the most common (or most stable) isotope, ordered by Z.
const TABLE := "H:Hydrogen:1,He:Helium:4,Li:Lithium:7,Be:Beryllium:9,B:Boron:11,C:Carbon:12,N:Nitrogen:14,O:Oxygen:16,F:Fluorine:19,Ne:Neon:20,Na:Sodium:23,Mg:Magnesium:24,Al:Aluminium:27,Si:Silicon:28,P:Phosphorus:31,S:Sulfur:32,Cl:Chlorine:35,Ar:Argon:40,K:Potassium:39,Ca:Calcium:40,Sc:Scandium:45,Ti:Titanium:48,V:Vanadium:51,Cr:Chromium:52,Mn:Manganese:55,Fe:Iron:56,Co:Cobalt:59,Ni:Nickel:58,Cu:Copper:63,Zn:Zinc:64,Ga:Gallium:69,Ge:Germanium:74,As:Arsenic:75,Se:Selenium:80,Br:Bromine:79,Kr:Krypton:84,Rb:Rubidium:85,Sr:Strontium:88,Y:Yttrium:89,Zr:Zirconium:90,Nb:Niobium:93,Mo:Molybdenum:98,Tc:Technetium:98,Ru:Ruthenium:102,Rh:Rhodium:103,Pd:Palladium:106,Ag:Silver:107,Cd:Cadmium:114,In:Indium:115,Sn:Tin:120,Sb:Antimony:121,Te:Tellurium:130,I:Iodine:127,Xe:Xenon:132,Cs:Caesium:133,Ba:Barium:138,La:Lanthanum:139,Ce:Cerium:140,Pr:Praseodymium:141,Nd:Neodymium:142,Pm:Promethium:145,Sm:Samarium:152,Eu:Europium:153,Gd:Gadolinium:158,Tb:Terbium:159,Dy:Dysprosium:164,Ho:Holmium:165,Er:Erbium:166,Tm:Thulium:169,Yb:Ytterbium:174,Lu:Lutetium:175,Hf:Hafnium:180,Ta:Tantalum:181,W:Tungsten:184,Re:Rhenium:187,Os:Osmium:192,Ir:Iridium:193,Pt:Platinum:195,Au:Gold:197,Hg:Mercury:202,Tl:Thallium:205,Pb:Lead:208,Bi:Bismuth:209,Po:Polonium:209,At:Astatine:210,Rn:Radon:222,Fr:Francium:223,Ra:Radium:226,Ac:Actinium:227,Th:Thorium:232,Pa:Protactinium:231,U:Uranium:238,Np:Neptunium:237,Pu:Plutonium:244,Am:Americium:243,Cm:Curium:247,Bk:Berkelium:247,Cf:Californium:251,Es:Einsteinium:252,Fm:Fermium:257,Md:Mendelevium:258,No:Nobelium:259,Lr:Lawrencium:266,Rf:Rutherfordium:267,Db:Dubnium:268,Sg:Seaborgium:269,Bh:Bohrium:270,Hs:Hassium:269,Mt:Meitnerium:278,Ds:Darmstadtium:281,Rg:Roentgenium:282,Cn:Copernicium:285,Nh:Nihonium:286,Fl:Flerovium:289,Mc:Moscovium:290,Lv:Livermorium:293,Ts:Tennessine:294,Og:Oganesson:294"

const CPK := {
	"H": "#f2f2f2", "C": "#3a3a3a", "N": "#3050f8", "O": "#ff2a1a", "F": "#90e050",
	"Cl": "#1ff01f", "Br": "#a62929", "I": "#940094", "S": "#ffd42a", "P": "#ff8000",
	"B": "#ffb5b5", "Si": "#d4b896", "Na": "#ab5cf2", "K": "#8f40d4", "Li": "#cc80ff",
	"Mg": "#8aff00", "Ca": "#3dff00", "Fe": "#e06633", "Cu": "#c88033", "Zn": "#7d80b0",
	"Co": "#f090a0", "Ni": "#50d050", "W": "#2194d6", "Pb": "#575961", "Al": "#bfa6a6",
	"Ti": "#bfc2c7", "Au": "#ffd123", "Ag": "#c0c0c0", "Pt": "#d0d0e0", "Sn": "#668080",
	"Cr": "#8a99c7", "Mn": "#9c7ac7", "U": "#008fff", "Hg": "#b8b8d0",
}
const NOBLE := ["He", "Ne", "Ar", "Kr", "Xe", "Rn", "Og"]
const DIATOMIC := ["H", "N", "O", "F", "Cl", "Br", "I"]
const VALENCE := {
	"H": 1, "B": 3, "C": 4, "N": 3, "O": 2, "F": 1, "Si": 4, "P": 3, "S": 2,
	"Cl": 1, "Br": 1, "I": 1, "Li": 1, "Na": 1, "K": 1, "Rb": 1, "Cs": 1,
	"Be": 2, "Mg": 2, "Ca": 2, "Sr": 2, "Ba": 2, "Al": 3, "Ti": 4, "W": 4, "Fe": 3,
}
# Madelung (Aufbau) filling order as [n, l].
const ORBITALS := [[1, 0], [2, 0], [2, 1], [3, 0], [3, 1], [4, 0], [3, 2], [4, 1], [5, 0], [4, 2],
	[5, 1], [6, 0], [4, 3], [5, 2], [6, 1], [7, 0], [5, 3], [6, 2], [7, 1]]

static var _elements := {}


static func _ensure() -> void:
	if not _elements.is_empty():
		return
	var z := 1
	for entry in TABLE.split(","):
		var p: PackedStringArray = entry.split(":")
		_elements[p[0]] = {"symbol": p[0], "name": p[1], "z": z, "a": int(p[2])}
		z += 1


static func element(symbol: String) -> Dictionary:
	_ensure()
	return _elements.get(symbol, {})


static func element_color(symbol: String) -> Color:
	if CPK.has(symbol):
		return Color.html(CPK[symbol])
	if symbol in NOBLE:
		return Color(0.4, 0.9, 1.0)
	return Color(0.72, 0.74, 0.8)


static func valence(symbol: String) -> int:
	return VALENCE.get(symbol, 2)


## Returns {symbol: count}, or {} when the formula can't be parsed.
static func parse_formula(formula: String) -> Dictionary:
	_ensure()
	var f := formula.strip_edges().replace("·", ".").replace("•", ".").replace("*", ".")
	var total := {}
	for part in f.split(".", false):
		var i := 0
		var digits := ""
		while i < part.length() and part[i].is_valid_int():
			digits += part[i]
			i += 1
		var mult := int(digits) if digits != "" else 1
		var counts := _parse_group(part.substr(i))
		if counts.is_empty():
			return {}
		_merge(total, counts, mult)
	return total


static func _parse_group(s: String) -> Dictionary:
	var stack: Array[Dictionary] = [{}]
	var i := 0
	while i < s.length():
		var ch := s[i]
		if ch in "([{":
			stack.push_back({})
			i += 1
		elif ch in ")]}":
			i += 1
			var r := _read_number(s, i)
			i = r[1]
			if stack.size() < 2:
				return {}
			var top: Dictionary = stack.pop_back()
			_merge(stack.back(), top, r[0])
		elif ch >= "A" and ch <= "Z":
			var sym := ch
			i += 1
			while i < s.length() and s[i] >= "a" and s[i] <= "z":
				sym += s[i]
				i += 1
			var r := _read_number(s, i)
			i = r[1]
			if not _elements.has(sym):
				return {}
			_merge(stack.back(), {sym: 1}, r[0])
		else:
			i += 1
	while stack.size() > 1:
		var top: Dictionary = stack.pop_back()
		_merge(stack.back(), top, 1)
	return stack[0]


static func _read_number(s: String, i: int) -> Array:
	var digits := ""
	while i < s.length() and s[i].is_valid_int():
		digits += s[i]
		i += 1
	return [int(digits) if digits != "" else 1, i]


static func _merge(into: Dictionary, counts: Dictionary, mult: int) -> void:
	for k in counts:
		into[k] = into.get(k, 0) + counts[k] * mult


## Electrons per shell (K, L, M...) using the Madelung rule; ignores the few known exceptions.
static func shell_occupancy(z: int) -> Array[int]:
	var occ: Array[int] = [0, 0, 0, 0, 0, 0, 0]
	var left := z
	for o in ORBITALS:
		if left <= 0:
			break
		var e := mini(2 * (2 * o[1] + 1), left)
		occ[o[0] - 1] += e
		left -= e
	while not occ.is_empty() and occ.back() == 0:
		occ.pop_back()
	return occ


## Schematic structure for a formula: {symbols, positions, bonds, lattice, truncated}.
static func build_structure(counts: Dictionary, seed_value: int) -> Dictionary:
	var total := 0
	for k in counts:
		total += int(counts[k])
	var scaled := counts.duplicate()
	var truncated := total > MAX_ATOMS
	if truncated:
		for k in scaled:
			scaled[k] = maxi(1, roundi(float(counts[k]) * MAX_ATOMS / total))

	if scaled.size() == 1:
		var sym: String = scaled.keys()[0]
		if sym in DIATOMIC and int(counts[sym]) <= 2:
			return _molecule([sym, sym] as Array[String], seed_value, false)
		return _lattice(sym)

	var heavy: Array[String] = []
	var hydrogens := 0
	for k in scaled:
		if k == "H":
			hydrogens = scaled[k]
		else:
			for i in int(scaled[k]):
				heavy.append(k)
	heavy.sort_custom(func(a, b): return valence(a) > valence(b))
	var symbols: Array[String] = heavy.duplicate()
	for i in hydrogens:
		symbols.append("H")
	return _molecule(symbols, seed_value, truncated)


static func _molecule(symbols: Array[String], seed_value: int, truncated: bool) -> Dictionary:
	var n := symbols.size()
	var free: Array[int] = []
	var heavy_count := 0
	for s in symbols:
		free.append(valence(s))
		if s != "H":
			heavy_count += 1
	var bonds: Array = []
	# Heavy atoms form a chain/tree, bonding to the most recent atom with spare valence.
	for i in range(1, heavy_count):
		var j := i - 1
		for k in range(i - 1, -1, -1):
			if free[k] > 0:
				j = k
				break
		bonds.append([j, i])
		free[j] -= 1
		free[i] -= 1
	for i in range(heavy_count, n):
		var best := -1
		for k in heavy_count:
			if free[k] > 0:
				best = k
				break
		if best == -1:
			best = (i % heavy_count) if heavy_count > 0 else i - 1
		if best >= 0:
			bonds.append([best, i])
			free[best] -= 1

	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var spread := pow(n, 1.0 / 3.0)
	var pos: Array[Vector3] = []
	for i in n:
		pos.append(Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * spread)
	for it in 200:
		var force: Array[Vector3] = []
		force.resize(n)
		for a in n:
			for b in range(a + 1, n):
				var d := pos[a] - pos[b]
				var l2 := maxf(d.length_squared(), 0.04)
				if l2 > 16.0:
					continue
				var f := d * (0.5 / (l2 * sqrt(l2)))
				force[a] += f
				force[b] -= f
		for bond in bonds:
			var a: int = bond[0]
			var b: int = bond[1]
			var rest := 0.7 if symbols[a] == "H" or symbols[b] == "H" else 1.0
			var d := pos[b] - pos[a]
			var l := maxf(d.length(), 0.001)
			var f := d / l * (l - rest) * 0.6
			force[a] += f
			force[b] -= f
		var step := lerpf(0.25, 0.02, float(it) / 200.0)
		for i in n:
			pos[i] += force[i].limit_length(1.0) * step * 4.0
	var center := Vector3.ZERO
	for p in pos:
		center += p
	center /= maxf(n, 1)
	for i in n:
		pos[i] -= center
	return {"symbols": symbols, "positions": pos, "bonds": bonds, "lattice": false, "truncated": truncated}


static func _lattice(sym: String) -> Dictionary:
	var symbols: Array[String] = []
	var pos: Array[Vector3] = []
	var bonds: Array = []
	var index := {}
	for x in 3:
		for y in 3:
			for z in 3:
				index[Vector3i(x, y, z)] = symbols.size()
				symbols.append(sym)
				pos.append(Vector3(x - 1, y - 1, z - 1) * 1.1)
	for cell in index:
		for dir in [Vector3i(1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, 0, 1)]:
			if index.has(cell + dir):
				bonds.append([index[cell], index[cell + dir]])
	return {"symbols": symbols, "positions": pos, "bonds": bonds, "lattice": true, "truncated": false}
