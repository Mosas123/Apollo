#!/usr/bin/env python3
"""Compile the real MusicBrainz decoder and matching policy against recording fixtures."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Catalog/MusicBrainz/MusicBrainzClient.swift").read_text()
def declaration(marker):
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for end in range(opening, len(source)):
        if source[end] == "{":
            depth += 1
        elif source[end] == "}":
            depth -= 1
            if depth == 0:
                return source[start:end + 1]
    raise AssertionError(marker)

members = "\n".join(declaration(marker) for marker in (
    "private struct Response: Decodable", "private struct PlaybackURLRelation:",
    "private struct IdentityRecordingResponse:", "private static func creditIDs(",
    "static func decodePlaybackWitness(",
))
harness = "import Foundation\nstruct WitnessDecoder {\n" + members + "\n}\n" + r'''
@main struct Lab {
    static func main() throws {
        let names = ["Justice", "King Gizzard & The Lizard Wizard", "Tame Impala", "SZA"]
        let credits = names.map { ["name": $0, "artist": ["id": UUID().uuidString]] as [String:Any] }
        let links: [[String:Any]] = [
            ["type":"free streaming","target-type":"url","ended":false,"url":["resource":"https://www.deezer.com/track/4343840832"]],
            ["type":"free streaming","target-type":"url","ended":false,"url":["resource":"https://music.youtube.com/watch?v=vUw0fWWWP1Y"]]
        ]
        var row: [String:Any] = ["id": "05d6442f-6b0f-4df6-9a42-7805f6e7bc8c", "title":"Flower In A Hurricane", "length":221000, "isrcs":["USAT22606566","USAT22606646"], "artist-credit":credits, "relations":links]
        func decode(_ rows: [[String:Any]], count: Int = 1) throws -> CatalogueRecordingWitness? {
            let data = try JSONSerialization.data(withJSONObject:["recordings":rows,"count":count,"offset":0])
            return try WitnessDecoder.decodePlaybackWitness(data, trackID:"4343840832", title:"Flower In A Hurricane", artists:names,duration:221,code:"USAT22606566")
        }
        let good = try decode([row])
        precondition(good?.youtubeID == "vUw0fWWWP1Y" && good?.aliases.contains("USAT22606646") == true)
        let ambiguous = try decode([row,row],count:2)
        precondition(ambiguous == nil)
        row["relations"] = [links[1]]
        let unrelated = try decode([row])
        precondition(unrelated != nil && unrelated?.youtubeID == nil)
        row["isrcs"] = ["FR6P12602660"]
        let score = try decode([row])
        precondition(score == nil)
        print("RECORDING_WITNESS_DECODER_PASS")
    }
}
'''
with tempfile.TemporaryDirectory() as directory:
    src = Path(directory) / "WitnessLab.swift"
    exe = Path(directory) / "witness"
    src.write_text(harness)
    subprocess.run(["swiftc","-swift-version","6","-parse-as-library","Apollo/Core/Metadata/TextMatch.swift","Apollo/Core/Metadata/MusicVersionPolicy.swift",str(src),"-o",str(exe)],check=True)
    subprocess.run([str(exe)],check=True)
