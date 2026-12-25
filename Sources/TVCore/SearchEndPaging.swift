/// Global Search normally fetches the next page when its footer becomes visible. Jumping to the last
/// loaded card must not turn that movement into a loop of new requests, even if a pending page finishes.
public enum SearchEndPaging: Equatable, Sendable {
    case automatic
    case pausedAfterJump

    public func allowsAutomaticLoad(footerVisible: Bool) -> Bool {
        self == .automatic && footerVisible
    }
}
