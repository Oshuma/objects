"""Runs one CadQuery script (read from stdin) and writes the result as binary STL.

Usage: python worker.py OUT.stl
Exits 0 on success; on failure prints the error to stderr and exits 1.
"""

import builtins
import math
import sys

import cadquery as cq

ALLOWED_MODULES = {"cadquery", "math", "OCP"}
SAFE_BUILTINS = [
    "abs", "all", "any", "bool", "dict", "divmod", "enumerate", "filter", "float", "int", "isinstance",
    "len", "list", "map", "max", "min", "pow", "range", "reversed", "round", "set", "slice", "sorted",
    "sum", "tuple", "zip", "True", "False", "None", "Exception", "ValueError", "ZeroDivisionError",
]


def guarded_import(name, globals=None, locals=None, fromlist=(), level=0):
    if name.split(".")[0] not in ALLOWED_MODULES:
        raise ImportError(f"import of '{name}' is not allowed")
    return builtins.__import__(name, globals, locals, fromlist, level)


def to_shape(result):
    if isinstance(result, cq.Workplane):
        solids = [v for v in result.vals() if isinstance(v, cq.Shape)]
        if not solids:
            raise ValueError("result contains no solids")
        return solids[0] if len(solids) == 1 else cq.Compound.makeCompound(solids)
    if isinstance(result, cq.Assembly):
        return result.toCompound()
    if isinstance(result, cq.Shape):
        return result
    raise ValueError("assign a cadquery Workplane or Shape to 'result'")


def main():
    out_path = sys.argv[1]
    code = sys.stdin.read()
    env_builtins = {name: getattr(builtins, name) for name in SAFE_BUILTINS}
    env_builtins["__import__"] = guarded_import
    scope = {"__builtins__": env_builtins, "cq": cq, "math": math}
    exec(compile(code, "<part>", "exec"), scope)
    if "result" not in scope:
        raise ValueError("the script must assign the final solid to 'result'")
    shape = to_shape(scope["result"])
    box = shape.BoundingBox()
    # The app positions parts by their bounding-box centre.
    shape = shape.translate(cq.Vector(-box.center.x, -box.center.y, -box.center.z))
    tolerance = max(0.01, box.DiagonalLength * 0.0005)
    cq.exporters.export(shape, out_path, exportType="STL", tolerance=tolerance, angularTolerance=0.15)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa: BLE001 - every failure goes back to the app as text
        print(f"{type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)
