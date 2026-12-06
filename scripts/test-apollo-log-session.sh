#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

temp_dir="$(mktemp -d)"
trap 'rm -rf "$temp_dir"' EXIT

# Build only the logging code on the macOS runner; no signing or iOS
# simulator required. A tiny stub supplies ApolloTubeLog's public interface.
cat > "$temp_dir/ApolloTube.swift" <<'SWIFT'
public enum ApolloTubeLog {
    public enum Level { case debug, info, notice, error }
    public static var handler: (@Sendable (String, Level) -> Void)? {
        get { nil }
        set {}
    }
}
SWIFT

swiftc -swift-version 6 -emit-library -emit-module -module-name ApolloTube \
  "$temp_dir/ApolloTube.swift" \
  -emit-module-path "$temp_dir/ApolloTube.swiftmodule" \
  -o "$temp_dir/libApolloTube.dylib"

# Compile the actual implementation with only its two filesystem roots
# redirected. Never touch real Documents or Application Support.
python3 - "$temp_dir/Log.swift" <<'PY'
import pathlib, sys
s = pathlib.Path("Apollo/Utilities/Log.swift").read_text()
old = '''FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Diagnostics", isDirectory: true)'''
assert s.count(old) == 1
s = s.replace(old, 'URL(fileURLWithPath: ProcessInfo.processInfo.environment["FILELOG_TEST_DIR"]!, isDirectory: true).appendingPathComponent("Diagnostics", isDirectory: true)')
old = 'FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first'
assert s.count(old) == 1
s = s.replace(old, 'URL(fileURLWithPath: ProcessInfo.processInfo.environment["FILELOG_TEST_DIR"]!, isDirectory: true).appendingPathComponent("legacy", isDirectory: true)')
pathlib.Path(sys.argv[1]).write_text(s)
PY
swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library \
  -I "$temp_dir" -L "$temp_dir" -lApolloTube \
  "$temp_dir/Log.swift" tests/Logging/FileLogLaunchChecks.swift \
  -o "$temp_dir/file-log-launch-checks"

for mode in explicit implicit; do
  mkdir -p "$temp_dir/$mode/Diagnostics" "$temp_dir/$mode/legacy"
  FILELOG_TEST_DIR="$temp_dir/$mode" DYLD_LIBRARY_PATH="$temp_dir" "$temp_dir/file-log-launch-checks" "--$mode"
done

# Ensure startup owns the reset, not scenePhase or foreground notifications.
grep -Fq 'FileLog.shared.beginNewLaunch()' Apollo/ApolloApp.swift
grep -Fq 'APP_LOG_SESSION_START build=' Apollo/ApolloApp.swift
grep -Fq 'self.prepareLaunchFileIfNeeded(url)' Apollo/Utilities/Log.swift
grep -Fq 'try Data().write(to: url, options: .atomic)' Apollo/Utilities/Log.swift
grep -Fq 'appendingPathComponent("log.previous.txt")' Apollo/Utilities/Log.swift

echo 'Apollo log reset per process checks passed'
