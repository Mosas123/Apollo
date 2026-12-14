import Foundation

// D2.1: typed query syntax. Filters are search hints, not proof of a match.
struct DeezerAdvancedQuery: Sendable {
    var artist: String? = nil
    var album: String? = nil
    var track: String? = nil
    var label: String? = nil
    var minimumDuration: Int? = nil
    var maximumDuration: Int? = nil
    var minimumBPM: Int? = nil
    var maximumBPM: Int? = nil

    func encodedQuery() throws -> String {
        var terms: [String] = []
        for (field, value) in [("artist", artist), ("album", album), ("track", track), ("label", label)] {
            guard let value else { continue }
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.utf8.count <= 160,
                  !clean.contains("\""), !clean.contains("\\"),
                  !clean.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { throw DeezerHTTPError.invalidQuery }
            terms.append("\(field):\"\(clean)\"")
        }
        func range(_ lower: Int?, _ upper: Int?, bound: ClosedRange<Int>, prefix: String) throws {
            guard lower.map(bound.contains) ?? true, upper.map(bound.contains) ?? true,
                  lower == nil || upper == nil || lower! <= upper! else {
                throw DeezerHTTPError.invalidQuery
            }
            if let lower { terms.append("\(prefix)_min:\(lower)") }
            if let upper { terms.append("\(prefix)_max:\(upper)") }
        }
        try range(minimumDuration, maximumDuration, bound: 1...86400, prefix: "dur")
        try range(minimumBPM, maximumBPM, bound: 1...1000, prefix: "bpm")
        let query = terms.joined(separator: " ")
        guard !query.isEmpty, query.utf8.count <= 512 else { throw DeezerHTTPError.invalidQuery }
        return query
    }
}

enum DeezerExactCode: Hashable, Sendable {
    case isrc(String)
    case upc(String)

    var kind: DeezerSearchKind {
        switch self {
        case .isrc: return .track
        case .upc: return .album
        }
    }

    static func normalizedISRC(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.utf8.count == 12,
              code.range(of: "^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$", options: .regularExpression) != nil else { return nil }
        return code
    }

    static func normalizedUPC(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(code.utf8)
        guard [12, 13].contains(bytes.count), bytes.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let digits = bytes.map { Int($0 - 48) }
        let sum = digits.dropLast().reversed().enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 3 : 1) }
        guard digits.last == (10 - sum % 10) % 10, digits.contains(where: { $0 != 0 }) else { return nil }
        return bytes.count == 12 ? "0" + code : code
    }

    func request() throws -> URLRequest {
        let component: String
        switch self {
        case .isrc(let raw):
            guard let code = Self.normalizedISRC(raw) else { throw DeezerRouteError.invalidID }
            component = "isrc:\(code)"
        case .upc(let raw):
            guard let normalized = Self.normalizedUPC(raw) else { throw DeezerRouteError.invalidID }
            // Canonical 13-digit cache/request key, preserving significant zeros.
            component = "upc:\(normalized)"
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.deezer.com"
        parts.path = "/\(kind.rawValue)/\(component)"
        guard let url = parts.url else { throw DeezerHTTPError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func matches(_ value: String?) -> Bool {
        guard let value else { return false }
        switch self {
        case .isrc(let raw):
            guard let expected = Self.normalizedISRC(raw) else { return false }
            return Self.normalizedISRC(value) == expected
        case .upc(let raw):
            guard let expected = Self.normalizedUPC(raw) else { return false }
            return Self.normalizedUPC(value) == expected
        }
    }
}
