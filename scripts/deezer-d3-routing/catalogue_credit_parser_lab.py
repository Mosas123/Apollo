#!/usr/bin/env python3
"""Run the actual byline functions with the production ArtistCredits parser."""
from pathlib import Path
import subprocess
import tempfile

source = Path("Apollo/Networking/Models/YTItem.swift").read_text()
start = source.index("private func cataloguePerformerCredits(")
end = source.index("private func extractResponsiveThumbnail(", start)
functions = source[start:end]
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
        print("CATALOGUE_CREDIT_PARSER_PASS")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    swift = Path(directory) / "CreditParserLab.swift"
    exe = Path(directory) / "credit-parser"
    swift.write_text(harness)
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
                    "ApolloTube/ApolloTube/Sync/ArtistCredits.swift", str(swift), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
