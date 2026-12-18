#!/usr/bin/env python3
"""Replay actual catalogue search page traversal and duration extraction."""
from pathlib import Path
import subprocess, tempfile

source = Path("Apollo/Search/SearchParser.swift").read_text()
start = source.index("    static func catalogueSearchPage(")
end = source.index("    /// Diagnostic-only traversal", start)
harness = r'''
import Foundation
struct SearchSection { let rows: [String] }
enum SearchParser {
    static func parseSearchResults(from json: [String: Any]) -> [SearchSection] {
        let contents = json["contents"] as? [String: Any]
        let list = contents?["sectionListRenderer"] as? [String: Any]
        let sections = list?["contents"] as? [[String: Any]] ?? []
        return sections.map { section in
            let shelf = section["musicShelfRenderer"] as? [String: Any]
            let items = shelf?["contents"] as? [[String: Any]] ?? []
            return SearchSection(rows: items.compactMap { $0["fixture"] as? String })
        }
    }
'''
tests = r'''
}
@main struct Lab {
    static func main() {
        func payload(_ shelves: [[String: Any]]) -> [String: Any] {
            ["contents": ["sectionListRenderer": ["contents": shelves]]]
        }
        let legacy: [String: Any] = ["musicShelfRenderer": [
            "contents": [["fixture": "song1"]],
            "continuations": [["nextContinuationData": ["continuation": "legacy"]]]
        ]]
        let first = SearchParser.catalogueSearchPage(from: payload([legacy]))
        precondition(first.sections.flatMap { $0.rows } == ["song1"] && first.continuation == "legacy")
        let modernToken: [String: Any] = ["continuationItemRenderer": [
            "continuationEndpoint": ["continuationCommand": ["token": "modern"]]
        ]]
        let modernShelf: [String: Any] = ["musicShelfRenderer": ["contents": [["fixture": "song2"], modernToken]]]
        let modern = SearchParser.catalogueSearchPage(from: payload([modernShelf]))
        precondition(modern.sections.flatMap { $0.rows } == ["song2"] && modern.continuation == "modern")
        let continuation: [String: Any] = ["continuationContents": ["musicShelfContinuation": ["items": [["fixture": "song3"]]]]]
        let next = SearchParser.catalogueSearchPage(from: continuation)
        precondition(next.sections.flatMap { $0.rows } == ["song3"] && next.continuation == nil)
        let action: [String: Any] = ["onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": [["fixture": "song4"]]]]]]
        precondition(SearchParser.catalogueSearchPage(from: action).sections.flatMap { $0.rows } == ["song4"])
        let selected: [String: Any] = ["contents": ["tabbedSearchResultsRenderer": ["tabs": [
            ["tabRenderer": ["content": ["sectionListRenderer": ["contents": [legacy]]]]],
            ["tabRenderer": ["selected": true, "content": ["sectionListRenderer": ["contents": [modernShelf]]]]]
        ]]]]
        precondition(SearchParser.catalogueSearchPage(from: selected).sections.flatMap { $0.rows } == ["song2"])
        precondition(SearchParser.catalogueSearchPage(from: [:]).continuation == nil)
        func flex(_ value: String) -> [String: Any] {
            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": value]]]]]
        }
        precondition(DurationFormat.parseRendererDuration(["flexColumns": [flex("Song"), flex("Artist"), flex("3:54")]]) == 234)
        precondition(DurationFormat.parseRendererDuration(["flexColumns": [flex("Song"), flex("Artist"), flex("2020")]]) == 0)
        precondition(DurationFormat.parseRendererDuration(["flexColumns": [flex("Song"), flex("2:57"), flex("3:54")]]) == 177)
        print("APOLLOTUBE_SEARCH_PAGE_PASS cases=9")
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    src = Path(tmp) / "SearchPageLab.swift"
    src.write_text(harness + source[start:end] + tests)
    exe = Path(tmp) / "lab"
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
        str(src), "ApolloTube/ApolloTube/Formatting/DurationFormat.swift", "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
