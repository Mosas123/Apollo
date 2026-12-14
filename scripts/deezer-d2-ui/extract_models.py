#!/usr/bin/env python3
"""Compile projection tests from actual UI declarations, without unrelated parser/DB dependencies."""
import os
from pathlib import Path

source = Path("Apollo/Networking/Models/YTItem.swift").read_text()
search = Path("Apollo/Search/SearchParser.swift").read_text()

def block(start, end, close=False, text=source):
    assert text.count(start) == 1, start
    tail = text.split(start, 1)[1]
    assert end in tail, end
    return start + tail.split(end, 1)[0].rstrip() + ("\n}" if close else "") + "\n"

parts = [
    block("struct YTArtist:", "/// Bare 4-digit"),
    block("enum YTItem {", "    static func fromResponsiveListItem", True),
    block("enum ContentKind:", "struct SongItem:"),
    block("struct SongItem:", "    /// The watch endpoint's music type", True),
]
for name in ["AlbumItem", "ArtistItem", "PlaylistItem", "PodcastItem", "EpisodeItem"]:
    parts.append(block("struct " + name + " {", "    static func from(", True))
parts.append(block("struct SearchSection:", "enum SearchParser", text=search))
Path(os.environ["RUNNER_TEMP"], "CatalogueUIModelDeclarations.swift").write_text(
    "import Foundation\n\n" + "\n".join(parts)
)
print("Extracted actual UI stored fields/memberwise initializers; parser, entity and playback extensions not compiled.")
