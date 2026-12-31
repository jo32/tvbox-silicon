import Foundation
import Testing
@testable import TVCore

/// A file of `size` bytes modified on `day` days after 1970; a size of 0 is one the drive didn't give.
private func file(_ name: String, folder: Bool = false, size: Int64 = 0, day: Double? = nil, id: String? = nil) -> CloudFile {
    CloudFile(id: id ?? name, name: name, isFolder: folder, size: size, modified: day.map { Date(timeIntervalSince1970: $0 * 86_400) })
}
