// Native macOS launch smoke test. It checks only the target app's PID and visible window
// geometry, never reads chat records, and never changes security settings.
// Build: xcrun swiftc tools/verify_wechat_launch.swift -o .build/verify-wechat-launch
// Run: .build/verify-wechat-launch /path/to/WeChat.app
import AppKit
import CoreGraphics
import Foundation

let arguments = CommandLine.arguments
if arguments.count != 2 {
    fputs("Usage: verify-wechat-launch /path/to/WeChat.app\n", stderr)
    exit(2)
}
let target = URL(fileURLWithPath: arguments[1], isDirectory: true).resolvingSymlinksInPath()
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
process.arguments = ["-n", target.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    fputs("open failed\n", stderr)
    exit(1)
}

func runningApp() -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { $0.bundleURL?.resolvingSymlinksInPath().path == target.path }
}

func windows(for pid: pid_t) -> [CGWindowID] {
    guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
    return info.compactMap { item in
        guard item[kCGWindowOwnerPID as String] as? Int == Int(pid),
              item[kCGWindowLayer as String] as? Int == 0,
              let bounds = item[kCGWindowBounds as String] as? [String: Any],
              (bounds["Width"] as? Double ?? 0) >= 100,
              (bounds["Height"] as? Double ?? 0) >= 100,
              let number = item[kCGWindowNumber as String] as? UInt32 else { return nil }
        return number
    }
}

let deadline = Date().addingTimeInterval(65)
var observedPID: pid_t?
var startedAt: Date?
var visibleSince: Date?
var finalWindows: [CGWindowID] = []
while Date() < deadline {
    if let app = runningApp(), !app.isTerminated {
        if observedPID == nil {
            observedPID = app.processIdentifier
            startedAt = Date()
            _ = app.activate(options: [.activateAllWindows])
        }
        guard app.processIdentifier == observedPID else {
            fputs("Target process restarted during validation\n", stderr)
            exit(1)
        }
        finalWindows = windows(for: app.processIdentifier)
        if !finalWindows.isEmpty {
            if visibleSince == nil { visibleSince = Date() }
            if let startedAt, let visibleSince,
               Date().timeIntervalSince(startedAt) >= 30,
               Date().timeIntervalSince(visibleSince) >= 10 {
                let report: [String: Any] = [
                    "app": target.path,
                    "pid": Int(app.processIdentifier),
                    "visibleWindowIds": finalWindows,
                    "aliveSeconds": Int(Date().timeIntervalSince(startedAt)),
                    "windowVisibleSeconds": Int(Date().timeIntervalSince(visibleSince)),
                ]
                let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            }
        } else {
            visibleSince = nil
        }
    } else if observedPID != nil {
        fputs("Target app exited before startup validation completed\n", stderr)
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
}
fputs("No stable visible window appeared within 65 seconds\n", stderr)
exit(1)
