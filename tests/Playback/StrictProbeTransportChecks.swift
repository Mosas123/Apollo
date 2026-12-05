import Foundation
@main struct TransportChecks {
    static func main() async {
        let base = CommandLine.arguments[1]
        var count = 0
        for (path, expected) in [("ok",true),("full",false),("redirect",false),("error",false),("short",false),("long",false),("html",false),("missing",false),("wrong",false),("encoded",false)] {
            let url = URL(string: base + "/" + path)!
            let actual = await StrictSourceProbe.perform(url, configuration: .ephemeral)
            print("TRANSPORT_CASE \(path) expected=\(expected) actual=\(actual)")
            precondition(actual == expected, path)
            count += 1
        }
        let rejected = await StrictSourceProbe.reachable(base + "/ok")
        precondition(!rejected); count += 1
        let pending = Task { await StrictSourceProbe.perform(URL(string: base + "/cancel")!, configuration: .ephemeral) }
        try? await Task.sleep(for: .milliseconds(150))
        let started = ProcessInfo.processInfo.systemUptime
        pending.cancel()
        let cancelled = await pending.value
        precondition(!cancelled && ProcessInfo.processInfo.systemUptime - started < 1.5)
        count += 1
        print("STRICT_PROBE_TRANSPORT_PASS cases=\(count)")
    }
}
