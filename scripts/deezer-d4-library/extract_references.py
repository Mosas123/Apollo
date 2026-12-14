"""Use actual playlist/download entity declarations, with marker GRDB protocols from SongEntity extraction."""
from pathlib import Path
import sys

parts = ["import Foundation"]
for name in ["PlaylistEntity", "PlaylistSongMap", "DownloadedTrackEntity"]:
    src = Path("Apollo/Database/Entities", name + ".swift").read_text()
    assert src.count("import GRDB") == 1
    parts.append(src.replace("import GRDB", ""))
Path(sys.argv[1]).write_text("\n\n".join(parts))
