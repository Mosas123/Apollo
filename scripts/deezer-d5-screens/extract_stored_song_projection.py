"""Extract actual stored-song conversions for Swift tests without GRDB or UI."""
from pathlib import Path
import sys

out = Path(sys.argv[1])
src = Path("Apollo/Networking/Models/YTItem.swift").read_text()
start = "// MARK: - Convenience Init from Entities"
end = "extension AlbumItem {"
assert src.count(start) == 1
tail = src.split(start, 1)[1]
assert tail.count(end) == 1
conversion = tail.split(end, 1)[0]
start = "extension Sequence where Element == SongEntity {"
end = "// MARK: - Extract Helpers"
assert src.count(start) == 1
seq = start + src.split(start, 1)[1].split(end, 1)[0]
parts = ["import Foundation", "protocol MutablePersistableRecord {}", conversion, seq]
for name in ("DownloadedTrackEntity", "SpeedDialEntry"):
    entity = Path("Apollo/Database/Entities", name + ".swift").read_text()
    assert entity.count("import GRDB") == 1
    parts.append(entity.replace("import GRDB", ""))
out.write_text("\n\n".join(parts))
