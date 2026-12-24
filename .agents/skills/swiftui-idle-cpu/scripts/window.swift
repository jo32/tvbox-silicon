// window.swift <pid>: the number of the app's window, for screencapture. Fails when nothing would be drawn.
import CoreGraphics
import Foundation
func fail(_ why: String) -> Never { FileHandle.standardError.write(Data((why + "\n").utf8)); exit(1) }
guard CommandLine.arguments.count > 1, let pid = Int(CommandLine.arguments[1]) else { fail("window.swift <pid>") }
if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { fail("the display is asleep: windows are not drawn, so CPU would read near zero") }
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where window["kCGWindowOwnerPID"] as? Int == pid {
    if let bounds = window["kCGWindowBounds"] as? [String: Double], bounds["Width"] ?? 0 > 300, let number = window["kCGWindowNumber"] {
        print(number); exit(0)
    }
}
fail("no window of \(pid) is on screen")
