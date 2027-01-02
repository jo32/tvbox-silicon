import Foundation

/// What holds this app's memory, by the tag the system gives each region (what `footprint` and Xcode's memory report
/// sort by), for the report of a launch that ended on screen low on memory: footprints of 1.1 to 2 GB on Apple TV and
/// iPad said how much, not what (dea7d5d4626d, b4a576fe1d03). Dirty and compressed pages, in MB, largest first; only
/// numbers. "untagged" is plain anonymous memory: the Java heap, Python and most native libraries' own arenas.
enum MemoryKinds {
    /// One walk over the app's regions: about 3,200 of them took 20-27 ms in the iPhone simulator (a 90 MB footprint,
    /// Java runtime started), on a utility thread. ErrorReports only asks at a large footprint or a memory warning.
    static func sample() -> String {
        walk().held
    }

    /// The same walk, also saying how much address space each kind has set aside, used or not.
    static func walk() -> (held: String, reserved: String) {
        var totals: [String: UInt64] = [:], spans: [String: UInt64] = [:]
        var address: vm_address_t = 0
        let task = mach_task_self_
        var walked = 0
        while walked < 200_000 {
            var size: vm_size_t = 0
            var info = vm_region_extended_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_extended_info_data_t>.size / MemoryLayout<natural_t>.size)
            var object: mach_port_t = 0
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    vm_region_64(task, &address, &size, VM_REGION_EXTENDED_INFO, $0, &count, &object)
                }
            }
            guard result == KERN_SUCCESS, size > 0 else { break }
            walked += 1
            let kind = Self.kind(Int32(info.user_tag))
            spans[kind, default: 0] += UInt64(size)
            // Shared mappings of files (the system's libraries) aren't the app's; shared video and GPU memory is.
            let mode = Int32(info.share_mode)
            let shared = mode == SM_SHARED || mode == SM_TRUESHARED
            if mode != SM_EMPTY, !(shared && kind == "untagged") {
                totals[kind, default: 0] += UInt64(info.pages_dirtied) + UInt64(info.pages_swapped_out)
            }
            let (next, overflow) = address.addingReportingOverflow(size)
            if overflow { break }
            address = next
        }
        let page = UInt64(getpagesize())
        var parts = largest(totals.mapValues { Int($0 * page / 1_048_576) })
        parts.append("urlcache=\(URLCache.shared.currentMemoryUsage / 1_048_576)")
        return (parts.joined(separator: " "), largest(spans.mapValues { Int($0 / 1_048_576) }).joined(separator: " "))
    }

    private static func largest(_ megabytes: [String: Int]) -> [String] {
        var shown = megabytes.filter { $0.value > 0 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        if shown.count > 7 {
            let rest = shown.dropFirst(6).reduce(0) { $0 + $1.value }
            shown = Array(shown.prefix(6)) + [("rest", rest)]
        }
        return shown.map { "\($0.key)=\($0.value)" }
    }

    /// A region's tag (<mach/vm_statistics.h>) as a kind of memory.
    static func kind(_ tag: Int32) -> String {
        switch tag {
        case 0: "untagged"
        case 1...13, 61: "malloc"
        case 21, 88, 100: "gpu"                       // IOKit, IOSurface, IOAccelerator: video frames, textures
        case 90...96, 101, 102, 106: "media"          // audio, video bitstreams, CoreMedia pools, caches, HLS
        case 42, 52, 54...58, 68, 70, 76, 77, 103: "images"   // CoreGraphics, CGImage, CoreImage, ImageIO, CoreUI
        case 51: "layers"                             // Core Animation
        case 63...65: "javascript"                    // JavaScriptCore
        case 255: "node"                              // V8 tags its heap 255 (VM_MEMORY_APPLICATION_SPECIFIC_16)
        case 30, 31: "stacks"
        case 62: "sqlite"
        case 109: "neural"
        default: "other"
        }
    }
}
