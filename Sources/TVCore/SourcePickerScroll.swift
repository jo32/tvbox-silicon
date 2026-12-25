import Foundation

/// Where a source picker opens (#9625, #5051): on the source already in use, not at the top of a long
/// list. A choice among the first few shows without scrolling — centered before the page was laid out,
/// a short list opened with its first rows under the search field (#6675) — and a choice that is not
/// on the page at all (another group, a kind filter) is not scrolled to.
public enum SourcePickerScroll {
    public static func target(picked: String?, visibleKeys: [String]) -> String? {
        guard let picked, let index = visibleKeys.firstIndex(of: picked), index >= 5 else { return nil }
        return picked
    }
}
