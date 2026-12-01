"""HTTP service that turns CadQuery scripts into binary STL meshes for Object Explorer.

POST /render {"code": "..."} -> 200 model/stl, or 4xx/5xx {"error": "..."}.
Each script runs in its own subprocess with CPU, file-size and time limits. Memory is capped by the
container (docker-compose.yml): an address-space rlimit makes OpenCASCADE hang instead of failing.
"""

import os
import resource
import subprocess
import sys
import tempfile

from fastapi import FastAPI
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel

TIMEOUT_S = int(os.environ.get("CAD_TIMEOUT_S", "60"))
MAX_CODE_CHARS = 20_000
WORKER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "worker.py")

app = FastAPI(title="Object Explorer CAD service")


class RenderRequest(BaseModel):
    code: str


def _limit_resources():
    resource.setrlimit(resource.RLIMIT_CPU, (TIMEOUT_S, TIMEOUT_S))
    resource.setrlimit(resource.RLIMIT_FSIZE, (200 * 1024 * 1024, 200 * 1024 * 1024))


@app.get("/health")
def health():
    return {"ok": True}


@app.post("/render")
def render(req: RenderRequest):
    if not req.code.strip():
        return JSONResponse({"error": "empty script"}, status_code=400)
    if len(req.code) > MAX_CODE_CHARS:
        return JSONResponse({"error": "script is too long"}, status_code=400)
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "part.stl")
        try:
            proc = subprocess.run(
                [sys.executable, WORKER, out],
                input=req.code,
                capture_output=True,
                text=True,
                timeout=TIMEOUT_S + 5,
                cwd=tmp,
                env={"PATH": os.environ.get("PATH", ""), "HOME": tmp},
                preexec_fn=_limit_resources,
            )
        except subprocess.TimeoutExpired:
            return JSONResponse({"error": f"script took longer than {TIMEOUT_S} s"}, status_code=422)
        if proc.returncode < 0:
            return JSONResponse({"error": f"script was stopped by the time or memory limit ({TIMEOUT_S} s CPU)"}, status_code=422)
        if proc.returncode != 0:
            message = proc.stderr.strip().splitlines()[-1] if proc.stderr.strip() else f"worker exited with {proc.returncode}"
            return JSONResponse({"error": message[:500]}, status_code=422)
        with open(out, "rb") as f:
            return Response(f.read(), media_type="model/stl")
