"""Puts the Pi's own code on the import path, so the replays run exactly what the Pi runs.

The Pi code lives in its own repository, https://github.com/hetptl1433/sparc-pi. Keep that checkout
next to this one (../sparc-pi), or set SPARC_PI_REPO to wherever it is.
"""
import os
import sys
from pathlib import Path

PI_REPO = Path(os.environ.get("SPARC_PI_REPO") or Path(__file__).resolve().parents[3] / "sparc-pi")
if not (PI_REPO / "controller" / "sparc_controller").is_dir():
    sys.exit(f"The replays run the Pi's code from sparc-pi, which isn't at {PI_REPO}.\n"
             "Clone https://github.com/hetptl1433/sparc-pi there, or set SPARC_PI_REPO.")
sys.path.insert(0, str(PI_REPO / "controller"))
