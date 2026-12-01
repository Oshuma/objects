class_name CadClient
extends Node
## Runs CadQuery scripts on the local CAD service (cad_service/) and returns triangle meshes.

const CACHE_DIR := "user://cache/cad"

var settings: Settings


## {ok, tris: PackedVector3Array (mm)} or {ok: false, error}.
func fetch(code: String) -> Dictionary:
	var cache_path := "%s/%s.stl" % [CACHE_DIR, code.md5_text()]
	if FileAccess.file_exists(cache_path):
		var tris := parse_stl(FileAccess.get_file_as_bytes(cache_path))
		if not tris.is_empty():
			return {"ok": true, "tris": tris}
	var http := HTTPRequest.new()
	http.timeout = 120.0
	add_child(http)
	var url := settings.cad_url.trim_suffix("/") + "/render"
	var err := http.request(url, PackedStringArray(["content-type: application/json"]), HTTPClient.METHOD_POST, JSON.stringify({"code": code}))
	if err != OK:
		http.queue_free()
		return {"ok": false, "error": "could not reach the CAD service (error %d)" % err}
	var res: Array = await http.request_completed
	http.queue_free()
	var result: int = res[0]
	var status: int = res[1]
	var body: PackedByteArray = res[3]
	if result != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "error": "CAD service unreachable at %s (result %d)" % [settings.cad_url, result]}
	if status != 200:
		var json = JSON.parse_string(body.get_string_from_utf8())
		var msg: String = str(json.get("error", "")) if json is Dictionary else body.get_string_from_utf8().left(300)
		return {"ok": false, "error": msg if msg != "" else "CAD service error %d" % status}
	var tris := parse_stl(body)
	if tris.is_empty():
		return {"ok": false, "error": "the CAD service returned an empty mesh"}
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)
	var f := FileAccess.open(cache_path, FileAccess.WRITE)
	if f:
		f.store_buffer(body)
	return {"ok": true, "tris": tris}


## Binary STL to a flat triangle list.
static func parse_stl(bytes: PackedByteArray) -> PackedVector3Array:
	var out := PackedVector3Array()
	if bytes.size() < 84:
		return out
	var count := bytes.decode_u32(80)
	if bytes.size() < 84 + count * 50:
		return out
	for i in count:
		var o := 84 + i * 50 + 12
		for v in 3:
			var p := o + v * 12
			out.append(Vector3(bytes.decode_float(p), bytes.decode_float(p + 4), bytes.decode_float(p + 8)))
	return out
