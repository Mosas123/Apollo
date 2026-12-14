"""Compile the real SongEntity and merge helper without linking GRDB."""
from pathlib import Path
import sys

src = Path("Apollo/Database/Entities/SongEntity.swift").read_text()
assert src.count("import GRDB") == 1
# Marker protocols only: this does not exercise SQLite/GRDB serialization.
src = src.replace("import GRDB", "protocol FetchableRecord {}\nprotocol PersistableRecord {}")
Path(sys.argv[1]).write_text(src)
