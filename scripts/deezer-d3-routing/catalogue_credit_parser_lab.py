#!/usr/bin/env python3
"""Run the actual byline functions with the production ArtistCredits parser."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Networking/Models/YTItem.swift").read_text()
start = source.index("func cataloguePerformerCredits(")
end = source.index("private func extractResponsiveThumbnail(", start)
functions = source[start:end]
parser = Path("Apollo/Search/SearchParser.swift").read_text()
top_start = parser.index("    private static func topRecordingMetadata(")
top_end = parser.index("    private static func runsText(", top_start)
top = parser[top_start:top_end].replace("private static func", "static func", 1)
assert "artists: metadata.artists" in parser and "duration: metadata.duration" in parser
functions += "\nstruct YTArtist { var name: String; var id: String? }\n"
functions += "enum TopCard {\n" + top + "\n}\n"
# Both functions are the real app implementation, not a copied approximation.
harness = """
import Foundation
""" + functions + """
@main struct CreditParserLab {
    static func plain(_ text: String) -> [String: Any] { ["text": text] }
    static func linked(_ text: String, _ id: String) -> [String: Any] {
        ["text": text, "navigationEndpoint": ["browseEndpoint": ["browseId": id]]]
    }
    static func check(_ name: String, _ runs: [[String: Any]], _ expected: [String]) {
        let actual = cataloguePerformerCredits(runs).map(\\.name)
        precondition(actual == expected, "\\(name): \\(actual)")
    }
    static func main() {
        check("linked collaborators", [plain("Song"),plain("•"),linked("Tame Impala","UCprimary"),
             plain(","),linked("JENNIE","UCguest"),plain("•"),linked("Dracula","MPREb_release"),plain("•"),plain("3:29")],
             ["Tame Impala","JENNIE"])
        check("plain collaborators", [plain("Tame Impala"),plain("&"),plain("JENNIE"),
             plain("•"),plain("Dracula"),plain("•"),plain("3:29")], ["Tame Impala","JENNIE"])
        check("linked secondary beyond bullet", [linked("Tame Impala","UCprimary"),plain("•"),
             linked("JENNIE","UCguest"),plain("•"),linked("Dracula","MPREb_release")], ["Tame Impala","JENNIE"])
        check("atomic band", [plain("Earth, Wind & Fire"),plain("•"),plain("3:29")], ["Earth, Wind & Fire"])
        check("numeric performer", [linked("311","UCnumeric"),plain("•"),plain("3:29")], ["311"])
        check("empty", [], [])
        let lux = TopCard.topRecordingMetadata(["subtitle": ["runs": [plain("Song"), plain(" • "),
            linked("ROSALÍA","UCrosalia"), plain(" & "), plain("Dougie F"), plain(" • "), plain("4:09")]]])
        precondition(lux.artists.map(\\.name) == ["ROSALÍA","Dougie F"] && lux.duration == 249)
        precondition(lux.artists[0].id == "UCrosalia")
        let berghain = TopCard.topRecordingMetadata(["subtitle": ["runs": [plain("Song"),plain(" • "),
            plain("ROSALÍA"),plain(", "),plain("Björk"),plain(" & "),plain("Yves Tumor"),plain(" • "),plain("2:59")]]])
        precondition(berghain.artists.map(\\.name) == ["ROSALÍA","Björk","Yves Tumor"] && berghain.duration == 179)
        let empty = TopCard.topRecordingMetadata(["subtitle": ["runs": [plain("Song"),plain(" • "), plain("1M views")]]])
        precondition(empty.artists.isEmpty && empty.duration == 0)
        print("CATALOGUE_CREDIT_PARSER_PASS topCards=3")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    swift = Path(directory) / "CreditParserLab.swift"
    exe = Path(directory) / "credit-parser"
    swift.write_text(harness)
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
                    "ApolloTube/ApolloTube/Sync/ArtistCredits.swift", "ApolloTube/ApolloTube/Formatting/DurationFormat.swift", str(swift), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
