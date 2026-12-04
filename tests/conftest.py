"""Fixtures der Lua-Tests (siehe umgebung.py)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from umgebung import env  # noqa: E402,F401
