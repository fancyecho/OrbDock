import CoreGraphics

/// Where a window is, or that it isn't anywhere.
///
/// An app's list of windows also holds ones it has put away: closed but kept for next time, never
/// shown yet, or a tab behind another. "Not on screen" is all that ScreenCaptureKit says about those,
/// and it says the same about a window that is open on another Space. Only the window server's own
/// records tell them apart.
enum WindowPlace: Equatable {
    case onScreen
    case otherSpace
    case minimized
    /// Hidden along with its app (⌘H).
    case hiddenWithApp
    /// Not to be found on any Space.
    case putAway

    init(isOnScreen: Bool, record: WindowRecord?) {
        if isOnScreen {
            self = .onScreen
        } else if let record, record.isOrderedIn {
            self = .otherSpace
        } else if let record, record.isMinimized {
            self = .minimized
        } else if let record, record.isHiddenWithApp {
            self = .hiddenWithApp
        } else {
            self = .putAway
        }
    }
}

/// What the window server has on record about a window, whichever app it belongs to.
struct WindowRecord: Equatable {
    let attributes: UInt64
    let tags: UInt64

    /// Part of its Space, whether or not that Space is the one showing.
    var isOrderedIn: Bool { attributes & 0x2 != 0 }
    var isMinimized: Bool { tags & (1 << 60) != 0 }
    var isHiddenWithApp: Bool { tags & (1 << 39) != 0 }
}

/// Reads those records. The functions are private; without them no window that is off screen can be
/// placed, and it is better to leave one out than to say it is somewhere it isn't.
enum WindowRecords {
    private typealias ConnectionID = @convention(c) () -> Int32
    private typealias QueryWindows = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    private typealias CopyResult = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias Advance = @convention(c) (CFTypeRef) -> Bool
    private typealias WindowID = @convention(c) (CFTypeRef) -> CGWindowID
    private typealias Flags = @convention(c) (CFTypeRef) -> UInt64

    private static let read: (([CGWindowID]) -> [CGWindowID: WindowRecord])? = {
        guard let connectionID = PrivateSymbol.find("SLSMainConnectionID", as: ConnectionID.self),
              let query = PrivateSymbol.find("SLSWindowQueryWindows", as: QueryWindows.self),
              let result = PrivateSymbol.find("SLSWindowQueryResultCopyWindows", as: CopyResult.self),
              let advance = PrivateSymbol.find("SLSWindowIteratorAdvance", as: Advance.self),
              let windowID = PrivateSymbol.find("SLSWindowIteratorGetWindowID", as: WindowID.self),
              let attributes = PrivateSymbol.find("SLSWindowIteratorGetAttributes", as: Flags.self),
              let tags = PrivateSymbol.find("SLSWindowIteratorGetTags", as: Flags.self) else { return nil }
        return { windows in
            guard let answer = query(connectionID(), windows as CFArray, Int32(windows.count))?.takeRetainedValue(),
                  let iterator = result(answer)?.takeRetainedValue() else { return [:] }
            var records: [CGWindowID: WindowRecord] = [:]
            while advance(iterator) {
                records[windowID(iterator)] = WindowRecord(attributes: attributes(iterator), tags: tags(iterator))
            }
            return records
        }
    }()

    static func of(_ windows: [CGWindowID]) -> [CGWindowID: WindowRecord] {
        windows.isEmpty ? [:] : read?(windows) ?? [:]
    }
}
