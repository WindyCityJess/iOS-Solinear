"""Before a Rust check in a fresh worktree or CI: tauri.windows.conf.json bundles target/win-stage,
and Tauri's build script fails while it is missing. Builds the real helper there; leaves a real stage alone.
(The installer's stage comes from app/stage-windows.ps1, which always starts from an empty folder.)"""
import os
import shutil
import subprocess
import sys
from pathlib import Path

app = Path(__file__).resolve().parents[2] / "app"
stage = app / "src-tauri" / "target" / "win-stage"
if os.name == "nt" and not (stage / "solinear-net.exe").exists():
    (stage / "bin").mkdir(parents=True, exist_ok=True)
    go = shutil.which("go") or os.path.expanduser("~/go-sdk/go/bin/go")
    sys.exit(subprocess.call([go, "build", "-o", str(stage / "solinear-net.exe"), "."], cwd=app / "helper"))
