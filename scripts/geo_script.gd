class_name GeoScript
extends RefCounted
## A small CAD-style language for part geometry, evaluated into a CSG tree. Units are mm, +Y is up
## and every primitive is centred on the origin. See REFERENCE for the syntax Claude is given.

const REFERENCE := """Geometry script reference (millimetres, +Y up, every primitive centred on the origin):
- Statements end with ';'. Comments: // and /* */. Variables: name = expr;
- Primitives:
  box([x, y, z], r=0)                      box; r rounds every edge
  cylinder(h, d, d2=d, fillet=0, axis="y")  d2 is the diameter at the +axis end (0 makes a cone); fillet rounds the outer rims
  tube(h, d, id, axis="y")                 hollow cylinder, outer d, inner id
  sphere(d)
  capsule(h, d, axis="y")
  torus(R, r, axis="y")                    R = radius to the tube centre, r = tube radius; axis is the ring's normal
  lathe([[r, y, fillet?], ...], angle=360, axis="y")   closed half cross-section revolved around the axis (r = distance from axis)
  extrude([[u, v, fillet?], ...], h, axis="z", r=0)    closed outline extruded through h along axis; (u, v) map to the other two axes in X, Y, Z order (axis "z": u->X, v->Y; "y": u->X, v->Z; "x": u->Y, v->Z); r rounds the edges of both end faces
  loft([[u, v], ...], [[u, v], ...], h, axis="y")      blends the first outline (at the -axis end) into the second (at the +axis end)
  sweep([[x, y, z], ...], d)               round wire of diameter d along a smoothed path (cables, handles, wires)
  helix(d, h, turns, wire, axis="y")       coil spring: outer diameter d, length h
  The optional third value of a point is a fillet radius that rounds that corner.
- Transforms apply to the statement or { block } that follows: translate([x, y, z]), rotate([ax, ay, az]) (degrees, about X then Y then Z), scale([x, y, z]), mirror([x, y, z]) (normal of the mirror plane).
- Booleans: union() { ... }, difference() { base; cutters... }, intersection() { ... }. Top-level statements are united.
- Loops and conditions: for (i = [0:5]) ..., for (i = [0:2:10]) ..., for (p = [[0, 0], [5, 5]]) ..., if (cond) ... else ...
- Expressions: + - * / % ^, comparisons, && || !, cond ? a : b, lists [a, b], indexing v[0], and sin cos tan asin acos atan atan2 (degrees), sqrt abs min max floor ceil round pow, PI.
The finished part is centred automatically, so build it wherever is convenient."""

const MAX_LEAVES := 300
const MAX_ITERATIONS := 4000
const MAX_DEPTH := 48

var _tokens: Array = []
var _pos := 0
var _error := ""
var _s := 1.0
var _mat: Material
var _leaves := 0
var _iterations := 0
var _depth := 0


## Returns {node: Node3D, aabb: AABB, error: String}. `s` converts mm to world units.
func build(source: String, s: float, mat: Material) -> Dictionary:
	_s = s
	_mat = mat
	var program := parse(source)
	if _error != "":
		return {"node": null, "aabb": AABB(), "error": _error}
	var root := CSGCombiner3D.new()
	for n in _exec_list(program, [{}]):
		root.add_child(n)
	if _error == "" and _leaves == 0:
		_error = "the script produced no geometry"
	if _error != "":
		root.free()
		return {"node": null, "aabb": AABB(), "error": _error}
	var box := _bounds(root, Transform3D.IDENTITY, false)
	# Centre the part on its bounding box, as the app positions parts by their centres.
	var centred := CSGCombiner3D.new()
	root.position = -box.get_center()
	centred.add_child(root)
	return {"node": centred, "aabb": AABB(box.position - box.get_center(), box.size), "error": ""}


## Parses only; returns "" or the first error.
func check(source: String) -> String:
	parse(source)
	return _error


func parse(source: String) -> Array:
	_error = ""
	_tokenize(source)
	_pos = 0
	var stmts := []
	while _error == "" and not _at("eof"):
		stmts.append(_statement())
	return stmts


# --- Tokenizer ----------------------------------------------------------------

func _tokenize(src: String) -> void:
	_tokens = []
	var i := 0
	var line := 1
	var n := src.length()
	while i < n:
		var c := src[i]
		if c == "\n":
			line += 1
			i += 1
		elif c in " \t\r":
			i += 1
		elif src.substr(i, 2) == "//":
			while i < n and src[i] != "\n":
				i += 1
		elif src.substr(i, 2) == "/*":
			var end := src.find("*/", i + 2)
			end = n if end == -1 else end + 2
			line += src.substr(i, end - i).count("\n")
			i = end
		elif c.is_valid_int() or (c == "." and i + 1 < n and src[i + 1].is_valid_int()):
			var j := i
			while j < n and (src[j].is_valid_int() or src[j] == "."):
				j += 1
			if j < n and src[j] in "eE" and j + 1 < n and (src[j + 1].is_valid_int() or src[j + 1] in "+-"):
				j += 2
				while j < n and src[j].is_valid_int():
					j += 1
			_tokens.append({"t": "num", "v": src.substr(i, j - i).to_float(), "line": line})
			i = j
		elif c == "_" or (c.to_lower() != c.to_upper()):
			var j := i
			while j < n and (src[j] == "_" or src[j].is_valid_int() or src[j].to_lower() != src[j].to_upper()):
				j += 1
			_tokens.append({"t": "id", "v": src.substr(i, j - i), "line": line})
			i = j
		elif c == "\"":
			var end := src.find("\"", i + 1)
			if end == -1:
				_fail("unterminated string", line)
				return
			_tokens.append({"t": "str", "v": src.substr(i + 1, end - i - 1), "line": line})
			i = end + 1
		else:
			var two := src.substr(i, 2)
			if two in ["==", "!=", "<=", ">=", "&&", "||"]:
				_tokens.append({"t": two, "line": line})
				i += 2
			elif c in "()[]{},;=+-*/%^:<>!?":
				_tokens.append({"t": c, "line": line})
				i += 1
			else:
				_fail("unexpected character '%s'" % c, line)
				return
	_tokens.append({"t": "eof", "line": line})


# --- Parser -------------------------------------------------------------------

func _peek() -> Dictionary:
	return _tokens[mini(_pos, _tokens.size() - 1)]


func _at(t: String) -> bool:
	return _peek().t == t


func _accept(t: String) -> bool:
	if _at(t):
		_pos += 1
		return true
	return false


func _expect(t: String) -> Dictionary:
	var tok := _peek()
	if tok.t != t:
		_fail("expected '%s' but found '%s'" % [t, tok.get("v", tok.t)], tok.line)
		return tok
	_pos += 1
	return tok


func _fail(msg: String, line := -1) -> void:
	if _error == "":
		_error = ("line %d: %s" % [line, msg]) if line >= 0 else msg


func _statement() -> Dictionary:
	var tok := _peek()
	if _accept(";"):
		return {"t": "block", "body": []}
	if _accept("{"):
		var body := []
		while _error == "" and not _at("}") and not _at("eof"):
			body.append(_statement())
		_expect("}")
		return {"t": "block", "body": body}
	if tok.t == "id" and tok.v == "for":
		_pos += 1
		_expect("(")
		var name: String = _expect("id").get("v", "")
		_expect("=")
		var iter := _expr()
		_expect(")")
		return {"t": "for", "var": name, "iter": iter, "body": _statement(), "line": tok.line}
	if tok.t == "id" and tok.v == "if":
		_pos += 1
		_expect("(")
		var cond := _expr()
		_expect(")")
		var then := _statement()
		var other = null
		if _at("id") and _peek().v == "else":
			_pos += 1
			other = _statement()
		return {"t": "if", "cond": cond, "then": then, "else": other}
	if tok.t == "id" and _tokens[mini(_pos + 1, _tokens.size() - 1)].t == "=":
		_pos += 2
		var e := _expr()
		_expect(";")
		return {"t": "assign", "name": tok.v, "expr": e}
	if tok.t == "id":
		_pos += 1
		_expect("(")
		var args := _args()
		_expect(")")
		var child = null
		if not _accept(";"):
			child = _statement()
		return {"t": "call", "name": tok.v, "args": args, "child": child, "line": tok.line}
	_fail("unexpected '%s'" % tok.get("v", tok.t), tok.line)
	_pos += 1
	return {"t": "block", "body": []}


func _args() -> Array:
	var args := []
	while _error == "" and not _at(")"):
		var name := ""
		if _at("id") and _tokens[mini(_pos + 1, _tokens.size() - 1)].t == "=":
			name = _peek().v
			_pos += 2
		args.append({"name": name, "expr": _expr()})
		if not _accept(","):
			break
	return args


func _expr() -> Dictionary:
	var c := _or()
	if _accept("?"):
		var a := _expr()
		_expect(":")
		var b := _expr()
		return {"t": "cond", "c": c, "a": a, "b": b}
	return c


func _or() -> Dictionary:
	var a := _and()
	while _accept("||"):
		a = {"t": "bin", "op": "||", "a": a, "b": _and()}
	return a


func _and() -> Dictionary:
	var a := _cmp()
	while _accept("&&"):
		a = {"t": "bin", "op": "&&", "a": a, "b": _cmp()}
	return a


func _cmp() -> Dictionary:
	var a := _add()
	while _peek().t in ["==", "!=", "<", ">", "<=", ">="]:
		var op: String = _peek().t
		_pos += 1
		a = {"t": "bin", "op": op, "a": a, "b": _add()}
	return a


func _add() -> Dictionary:
	var a := _mul()
	while _peek().t in ["+", "-"]:
		var op: String = _peek().t
		_pos += 1
		a = {"t": "bin", "op": op, "a": a, "b": _mul()}
	return a


func _mul() -> Dictionary:
	var a := _unary()
	while _peek().t in ["*", "/", "%"]:
		var op: String = _peek().t
		_pos += 1
		a = {"t": "bin", "op": op, "a": a, "b": _unary()}
	return a


func _unary() -> Dictionary:
	if _accept("-"):
		return {"t": "neg", "a": _unary()}
	if _accept("+"):
		return _unary()
	if _accept("!"):
		return {"t": "not", "a": _unary()}
	var base := _postfix()
	if _accept("^"):
		return {"t": "bin", "op": "^", "a": base, "b": _unary()}
	return base


func _postfix() -> Dictionary:
	var a := _primary()
	while _accept("["):
		a = {"t": "index", "a": a, "i": _expr()}
		_expect("]")
	return a


func _primary() -> Dictionary:
	var tok := _peek()
	match tok.t:
		"num":
			_pos += 1
			return {"t": "num", "v": tok.v}
		"str":
			_pos += 1
			return {"t": "str", "v": tok.v}
		"(":
			_pos += 1
			var e := _expr()
			_expect(")")
			return e
		"[":
			_pos += 1
			if _accept("]"):
				return {"t": "list", "items": []}
			var first := _expr()
			if _accept(":"):
				var second := _expr()
				if _accept(":"):
					var third := _expr()
					_expect("]")
					return {"t": "range", "a": first, "step": second, "b": third}
				_expect("]")
				return {"t": "range", "a": first, "step": null, "b": second}
			var items := [first]
			while _accept(","):
				if _at("]"):
					break
				items.append(_expr())
			_expect("]")
			return {"t": "list", "items": items}
		"id":
			_pos += 1
			if tok.v == "true" or tok.v == "false":
				return {"t": "num", "v": 1.0 if tok.v == "true" else 0.0}
			if _accept("("):
				var args := _args()
				_expect(")")
				return {"t": "fn", "name": tok.v, "args": args, "line": tok.line}
			return {"t": "var", "name": tok.v, "line": tok.line}
	_fail("unexpected '%s'" % tok.get("v", tok.t), tok.line)
	_pos += 1
	return {"t": "num", "v": 0.0}


# --- Expressions --------------------------------------------------------------

func _lookup(name: String, scopes: Array, line: int):
	for i in range(scopes.size() - 1, -1, -1):
		if scopes[i].has(name):
			return scopes[i][name]
	if name == "PI":
		return PI
	_fail("unknown variable '%s'" % name, line)
	return 0.0


func _eval(e: Dictionary, scopes: Array):
	if _error != "":
		return 0.0
	match e.t:
		"num", "str":
			return e.v
		"var":
			return _lookup(e.name, scopes, e.line)
		"neg":
			var v = _eval(e.a, scopes)
			if v is Array:
				return v.map(func(x): return -_num(x))
			return -_num(v)
		"not":
			return 0.0 if _truthy(_eval(e.a, scopes)) else 1.0
		"cond":
			return _eval(e.a, scopes) if _truthy(_eval(e.c, scopes)) else _eval(e.b, scopes)
		"list":
			return e.items.map(func(x): return _eval(x, scopes))
		"range":
			return _range(_num(_eval(e.a, scopes)), _num(_eval(e.step, scopes)) if e.step != null else 1.0, _num(_eval(e.b, scopes)))
		"index":
			var a = _eval(e.a, scopes)
			var i := int(_num(_eval(e.i, scopes)))
			if a is Array and i >= 0 and i < a.size():
				return a[i]
			_fail("index %d out of range" % i)
			return 0.0
		"fn":
			return _call_fn(e.name, e.args.map(func(x): return _eval(x.expr, scopes)), e.line)
		"bin":
			return _binary(e.op, _eval(e.a, scopes), _eval(e.b, scopes))
	return 0.0


func _binary(op: String, a, b):
	if op == "&&":
		return 1.0 if _truthy(a) and _truthy(b) else 0.0
	if op == "||":
		return 1.0 if _truthy(a) or _truthy(b) else 0.0
	if a is Array or b is Array:
		if op in ["+", "-"] and a is Array and b is Array and a.size() == b.size():
			var out := []
			for i in a.size():
				out.append(_binary(op, a[i], b[i]))
			return out
		if op in ["*", "/"] and a is Array and not b is Array:
			return a.map(func(x): return _binary(op, x, b))
		if op == "*" and b is Array and not a is Array:
			return b.map(func(x): return _binary(op, a, x))
		if op == "==":
			return 1.0 if a == b else 0.0
		if op == "!=":
			return 1.0 if a != b else 0.0
		_fail("can't apply '%s' to these values" % op)
		return 0.0
	var x := _num(a)
	var y := _num(b)
	match op:
		"+": return x + y
		"-": return x - y
		"*": return x * y
		"/": return x / y if y != 0.0 else 0.0
		"%": return fmod(x, y) if y != 0.0 else 0.0
		"^": return pow(x, y)
		"==": return 1.0 if is_equal_approx(x, y) else 0.0
		"!=": return 0.0 if is_equal_approx(x, y) else 1.0
		"<": return 1.0 if x < y else 0.0
		">": return 1.0 if x > y else 0.0
		"<=": return 1.0 if x <= y else 0.0
		">=": return 1.0 if x >= y else 0.0
	return 0.0


func _call_fn(name: String, a: Array, line: int):
	var f := func(i: int) -> float: return _num(a[i]) if i < a.size() else 0.0
	match name:
		"sin": return sin(deg_to_rad(f.call(0)))
		"cos": return cos(deg_to_rad(f.call(0)))
		"tan": return tan(deg_to_rad(f.call(0)))
		"asin": return rad_to_deg(asin(clampf(f.call(0), -1.0, 1.0)))
		"acos": return rad_to_deg(acos(clampf(f.call(0), -1.0, 1.0)))
		"atan": return rad_to_deg(atan(f.call(0)))
		"atan2": return rad_to_deg(atan2(f.call(0), f.call(1)))
		"sqrt": return sqrt(maxf(f.call(0), 0.0))
		"abs": return absf(f.call(0))
		"floor": return floorf(f.call(0))
		"ceil": return ceilf(f.call(0))
		"round": return roundf(f.call(0))
		"pow": return pow(f.call(0), f.call(1))
		"len": return float(a[0].size()) if not a.is_empty() and a[0] is Array else 0.0
		"min", "max":
			var vals: Array = a[0] if a.size() == 1 and a[0] is Array else a
			if vals.is_empty():
				return 0.0
			var r := _num(vals[0])
			for v in vals:
				r = minf(r, _num(v)) if name == "min" else maxf(r, _num(v))
			return r
	_fail("unknown function '%s'" % name, line)
	return 0.0


func _range(a: float, step: float, b: float) -> Array:
	var out := []
	if step == 0.0 or (b - a) / step < 0.0:
		return out
	var v := a
	while (step > 0.0 and v <= b + 1e-9) or (step < 0.0 and v >= b - 1e-9):
		out.append(v)
		v += step
		if out.size() > MAX_ITERATIONS:
			_fail("range is too long")
			break
	return out


func _num(v) -> float:
	if v is float or v is int:
		return float(v)
	if v is bool:
		return 1.0 if v else 0.0
	_fail("expected a number")
	return 0.0


func _truthy(v) -> bool:
	if v is Array:
		return not v.is_empty()
	if v is String:
		return v != ""
	return _num(v) != 0.0


func _vec3(v, fallback := Vector3.ZERO) -> Vector3:
	if v is Array:
		return Vector3(_num(v[0]) if v.size() > 0 else 0.0, _num(v[1]) if v.size() > 1 else 0.0, _num(v[2]) if v.size() > 2 else 0.0)
	if v == null:
		return fallback
	var x := _num(v)
	return Vector3(x, x, x)


func _points(v, dims: int) -> PackedVector3Array:
	var out := PackedVector3Array()
	if not v is Array:
		_fail("expected a list of points")
		return out
	for p in v.slice(0, Shapes.MAX_PATH_POINTS):
		if not p is Array or p.size() < 2:
			_fail("each point needs at least 2 numbers")
			return out
		var z := _num(p[2]) if p.size() > 2 else 0.0
		out.append(Vector3(_num(p[0]), _num(p[1]), z if dims == 3 else maxf(z, 0.0)))
	return out


# --- Statements ---------------------------------------------------------------

func _exec_list(stmts: Array, scopes: Array) -> Array:
	var out := []
	for st in stmts:
		if _error != "":
			break
		out.append_array(_exec(st, scopes))
	return out


func _exec(st: Dictionary, scopes: Array) -> Array:
	if _error != "":
		return []
	_depth += 1
	if _depth > MAX_DEPTH:
		_fail("nesting is too deep")
		_depth -= 1
		return []
	var out := []
	match st.t:
		"assign":
			scopes[-1][st.name] = _eval(st.expr, scopes)
		"block":
			out = _exec_list(st.body, scopes + [{}])
		"if":
			if _truthy(_eval(st.cond, scopes)):
				out = _exec(st.then, scopes)
			elif st["else"] != null:
				out = _exec(st["else"], scopes)
		"for":
			var items = _eval(st.iter, scopes)
			if not items is Array:
				_fail("for needs a list or range", st.line)
			else:
				var group := []
				for v in items:
					_iterations += 1
					if _iterations > MAX_ITERATIONS:
						_fail("too many loop iterations", st.line)
						break
					group.append_array(_exec(st.body, scopes + [{st["var"]: v}]))
					if _error != "":
						break
				out = [_group(group, Transform3D.IDENTITY)] if not group.is_empty() else []
		"call":
			out = _exec_call(st, scopes)
	_depth -= 1
	return out


func _named_args(st: Dictionary, scopes: Array, spec: Array) -> Dictionary:
	var out := {}
	var positional := 0
	for a in st.args:
		var v = _eval(a.expr, scopes)
		if a.name != "":
			out[a.name] = v
		elif positional < spec.size():
			out[spec[positional]] = v
			positional += 1
	return out


func _child_nodes(st: Dictionary, scopes: Array) -> Array:
	if st.child == null:
		return []
	if st.child.t == "block":
		return _exec_list(st.child.body, scopes + [{}])
	return _exec(st.child, scopes)


func _exec_call(st: Dictionary, scopes: Array) -> Array:
	var name: String = st.name
	match name:
		"translate", "rotate", "scale", "mirror":
			var a := _named_args(st, scopes, ["v"])
			var v := _vec3(a.get("v"), Vector3.ONE if name == "scale" else Vector3.ZERO)
			var t := Transform3D.IDENTITY
			match name:
				"translate":
					t.origin = v * _s
				"rotate":
					t.basis = Shapes.rotation_basis(v)
				"scale":
					t.basis = Basis.from_scale(v)
				"mirror":
					var nrm := v.normalized() if v.length() > 1e-9 else Vector3.RIGHT
					t.basis = Basis(Vector3.RIGHT - 2.0 * nrm * nrm.x, Vector3.UP - 2.0 * nrm * nrm.y, Vector3.BACK - 2.0 * nrm * nrm.z)
			var kids := _child_nodes(st, scopes)
			return [_group(kids, t)] if not kids.is_empty() else []
		"union", "difference", "intersection":
			var kids := _child_nodes(st, scopes)
			if kids.is_empty():
				return []
			for i in range(1, kids.size()):
				if name == "difference":
					kids[i].operation = CSGShape3D.OPERATION_SUBTRACTION
				elif name == "intersection":
					kids[i].operation = CSGShape3D.OPERATION_INTERSECTION
			return [_group(kids, Transform3D.IDENTITY)]
	var mesh := _primitive(st, scopes)
	if mesh == null:
		return []
	_leaves += 1
	if _leaves > MAX_LEAVES:
		_fail("too many primitives (limit %d)" % MAX_LEAVES, st.line)
		return []
	var leaf := CSGMesh3D.new()
	leaf.mesh = mesh
	leaf.material = _mat
	return [leaf]


func _group(nodes: Array, t: Transform3D) -> Node3D:
	var g := CSGCombiner3D.new()
	g.transform = t
	for n in nodes:
		g.add_child(n)
	return g


func _primitive(st: Dictionary, scopes: Array) -> ArrayMesh:
	var s := _s
	match st.name:
		"box", "cube":
			var a := _named_args(st, scopes, ["size", "r"])
			var size := _vec3(a.get("size"), Vector3.ONE).abs() * s
			return Shapes.rounded_box(size, _num(a.get("r", 0.0)) * s, true)
		"cylinder", "cone":
			var a := _named_args(st, scopes, ["h", "d", "d2", "fillet", "axis"])
			var h := _num(a.get("h", 1.0)) * s
			var d1 := _diameter(a, "d", "r", 1.0)
			d1 = _diameter(a, "d1", "r1", d1)
			var d2 := _diameter(a, "d2", "r2", 0.0 if st.name == "cone" else d1)
			var f := _num(a.get("fillet", 0.0)) * s
			var prof := PackedVector3Array([Vector3(0, -h * 0.5, 0), Vector3(d1 * 0.5 * s, -h * 0.5, f), Vector3(d2 * 0.5 * s, h * 0.5, f), Vector3(0, h * 0.5, 0)])
			return Shapes.lathe(prof, Visuals.axis_basis(str(a.get("axis", "y"))), 360.0, _segs(maxf(d1, d2) * s), true)
		"tube":
			var a := _named_args(st, scopes, ["h", "d", "id", "axis"])
			var h := _num(a.get("h", 1.0)) * s
			var ro := _diameter(a, "d", "r", 1.0) * 0.5 * s
			var ri := clampf(_num(a.get("id", 0.0)) * 0.5 * s, 0.0, ro * 0.98)
			var prof := PackedVector3Array([Vector3(ri, -h * 0.5, 0), Vector3(ro, -h * 0.5, 0), Vector3(ro, h * 0.5, 0), Vector3(ri, h * 0.5, 0)])
			return Shapes.lathe(prof, Visuals.axis_basis(str(a.get("axis", "y"))), 360.0, _segs(ro * 2.0), true)
		"sphere":
			var a := _named_args(st, scopes, ["d"])
			var d := _diameter(a, "d", "r", 1.0) * s
			return Shapes.mesh_for(_solid("sphere", Vector3.ONE * d / s, "y"), s, true)
		"capsule":
			var a := _named_args(st, scopes, ["h", "d", "axis"])
			var d := _diameter(a, "d", "r", 1.0)
			var axis := str(a.get("axis", "y"))
			return Shapes.mesh_for(_solid("capsule", _axis_size(axis, _num(a.get("h", 1.0)), d), axis), s, true)
		"torus":
			var a := _named_args(st, scopes, ["R", "r", "axis"])
			var big := absf(_num(a.get("R", 1.0)))
			var small := clampf(absf(_num(a.get("r", 0.25))), 0.0, big)
			var axis := str(a.get("axis", "y"))
			return Shapes.mesh_for(_solid("torus", _axis_size(axis, small * 2.0, (big + small) * 2.0), axis), s, true)
		"lathe":
			var a := _named_args(st, scopes, ["points", "angle", "axis"])
			var pts := _scaled(_points(a.get("points"), 2), s)
			for i in pts.size():
				pts[i].x = absf(pts[i].x)
			if pts.size() < 3:
				_fail("lathe needs at least 3 points", st.line)
				return null
			var extent := 0.0
			for p in pts:
				extent = maxf(extent, p.x * 2.0)
			return Shapes.lathe(pts, Visuals.axis_basis(str(a.get("axis", "y"))), clampf(_num(a.get("angle", 360.0)), 1.0, 360.0), _segs(extent), true)
		"extrude":
			var a := _named_args(st, scopes, ["points", "h", "axis", "r"])
			var pts := _scaled(_points(a.get("points"), 2), s)
			if pts.size() < 3:
				_fail("extrude needs at least 3 points", st.line)
				return null
			return Shapes.extrusion(pts, _num(a.get("h", 1.0)) * s, str(a.get("axis", "z")), _num(a.get("r", 0.0)) * s, true)
		"loft":
			var a := _named_args(st, scopes, ["points1", "points2", "h", "axis"])
			var p1 := _scaled(_points(a.get("points1"), 2), s)
			var p2 := _scaled(_points(a.get("points2"), 2), s)
			if p1.size() < 3 or p2.size() < 3:
				_fail("loft needs two outlines of at least 3 points", st.line)
				return null
			return Shapes.loft(p1, p2, _num(a.get("h", 1.0)) * s, str(a.get("axis", "y")), true)
		"sweep":
			var a := _named_args(st, scopes, ["path", "d"])
			var path := _scaled(_points(a.get("path"), 3), s)
			return Shapes.sweep(path, _diameter(a, "d", "r", 1.0) * 0.5 * s, true, true)
		"helix":
			var a := _named_args(st, scopes, ["d", "h", "turns", "wire", "axis"])
			return Shapes.helix(_num(a.get("h", 10.0)) * s, _diameter(a, "d", "r", 5.0) * s, maxf(_num(a.get("turns", 5.0)), 0.25), _num(a.get("wire", 0.5)) * s, str(a.get("axis", "y")), true)
	_fail("unknown function '%s'" % st.name, st.line)
	return null


func _diameter(a: Dictionary, d_key: String, r_key: String, fallback: float) -> float:
	if a.has(d_key):
		return absf(_num(a[d_key]))
	if a.has(r_key):
		return absf(_num(a[r_key])) * 2.0
	return fallback


func _segs(world_size: float) -> int:
	return clampi(int(24 + 18 * world_size), 24, 96)


func _scaled(p: PackedVector3Array, s: float) -> PackedVector3Array:
	for i in p.size():
		p[i] *= s
	return p


func _axis_size(axis: String, along: float, across: float) -> Vector3:
	var ai := Visuals.axis_vector(axis).abs().max_axis_index()
	var v := Vector3.ONE * across
	v[ai] = along
	return v


func _solid(shape: String, size: Vector3, axis: String) -> Dictionary:
	return {"shape": shape, "axis": axis, "size": size, "position": Vector3.ZERO, "rotation": Vector3.ZERO,
		"profile": PackedVector3Array(), "profile_end": PackedVector3Array(), "path": PackedVector3Array(),
		"wire_d": 0.0, "turns": 0.0, "revolve": 360.0, "corner_radius": 0.0, "edge_radius": 0.0}


## Bounding box of the solid (non-subtracted) leaves, in the root's frame.
func _bounds(n: Node, t: Transform3D, cut: bool) -> AABB:
	var box := AABB()
	var has := false
	for c in n.get_children():
		if not c is CSGShape3D:
			continue
		var ct: Transform3D = t * (c as Node3D).transform
		var c_cut: bool = cut or (c as CSGShape3D).operation == CSGShape3D.OPERATION_SUBTRACTION
		var b := AABB()
		var ok := false
		if c is CSGMesh3D and (c as CSGMesh3D).mesh and not c_cut:
			b = ct * (c as CSGMesh3D).mesh.get_aabb()
			ok = true
		elif c is CSGCombiner3D:
			b = _bounds(c, ct, c_cut)
			ok = b.size != Vector3.ZERO
		if ok:
			box = b if not has else box.merge(b)
			has = true
	return box
