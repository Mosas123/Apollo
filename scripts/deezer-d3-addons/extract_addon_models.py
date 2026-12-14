"""Extract actual standalone declarations, not hand-written addon model copies."""
from pathlib import Path
import sys

source = Path("Apollo/Core/MusicAddons/MusicAddonClient.swift").read_text()
def between(start, end):
    a = source.index(start)
    b = source.index(end, a + len(start))
    return source[a:b].strip()

parts = [
    "import Foundation",
    "protocol SettingsOption {}",
    between("struct AddonPlaybackRef:", "enum MusicAddonClientError:"),
    between("enum EclipseRecordingIdentity", "struct AddonTrack:"),
    between("struct AddonTrack:", "struct AddonAlbum:"),
    between("enum AddonStreamQuality:", "/// Search-tier hint"),
    between("struct AddonStream:", "/// Short-lived cache for addon search"),
]
Path(sys.argv[1]).write_text("\n\n".join(parts) + "\n")
