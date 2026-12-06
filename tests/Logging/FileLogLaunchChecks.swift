import Foundation

@main
struct FileLogLaunchChecks {
    static func main() throws {
        guard let url = FileLog.shared.fileURL else {
            fatalError("Private diagnostic log unavailable in macOS test runner")
        }
        // The test script redirects private and legacy roots to a fresh fixture.
        // Restore any pre-existing fixture after checking the real FileLog type.
        let previousURL = url.deletingLastPathComponent()
            .appendingPathComponent("log.previous.txt")
        let previous = try? Data(contentsOf: url)
        let oldBackup = try? Data(contentsOf: previousURL)
        defer {
            if let previous {
                try? previous.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
            if let oldBackup {
                try? oldBackup.write(to: previousURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: previousURL)
            }
        }
        let staleMarker = "STALE_FROM_PREVIOUS_PROCESS"
        try Data("\(staleMarker)\n".utf8).write(to: url, options: .atomic)

        let lazy = CommandLine.arguments.contains("--implicit")
        if !lazy {
            FileLog.shared.beginNewLaunch()
            let reset = try String(contentsOf: url, encoding: .utf8)
            precondition(reset.isEmpty, "Log was not cleared at process start")
        }

        FileLog.shared.append("launchTest", "INFO", "CURRENT_PROCESS")
        // Serial queue.sync is a fence for the async file append.
        FileLog.shared.beginNewLaunch()
        let current = try String(contentsOf: url, encoding: .utf8)
        precondition(current.contains("CURRENT_PROCESS"), "Current session line missing")
        precondition(!current.contains(staleMarker), "Previous session leaked into new log")
        let archived = try String(contentsOf: previousURL, encoding: .utf8)
        precondition(archived.contains(staleMarker), "Previous crash log was not retained")

        // Multiple app/window/foreground calls must NOT clear the active log.
        FileLog.shared.beginNewLaunch()
        let kept = try String(contentsOf: url, encoding: .utf8)
        precondition(kept == current, "Second session init cleared current log")
        let keptArchive = try String(contentsOf: previousURL, encoding: .utf8)
        precondition(keptArchive == archived, "Repeated init replaced the prior log")

        print("FileLog \(lazy ? "implicit" : "explicit") startup reset and reuse OK")
    }
}
