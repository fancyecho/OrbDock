import AppKit
import Carbon

/// Receives the keyboard while the Dock is being used with it.
///
/// The Dock's own panel must never take the keyboard, or every click on it would steal typing from
/// the app in front. This one-point panel does, only between summoning the Dock with the hotkey and
/// leaving it; it doesn't activate OrbDock, so the app in front stays in front.
final class DockKeyCatcher: NSPanel {
    var onKey: ((NSEvent) -> Void)?
    /// The keyboard went elsewhere: another window was clicked, another app came forward.
    var onLoseKeyboard: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .orbDock
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Every key ends here, handled or not: an unhandled one would only make the Mac beep.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            onKey?(event)
        } else {
            super.sendEvent(event)
        }
    }

    override func resignKey() {
        super.resignKey()
        onLoseKeyboard?()
    }

    func take(at point: CGPoint) {
        setFrameOrigin(point)
        orderFrontRegardless()
        makeKey()
    }
}

/// What a key press means while the Dock has the keyboard.
enum DockKeyCommand: Equatable {
    case previous
    case next
    case first
    case last
    case open
    case dismiss
    case type(String)

    init?(keyCode: Int, characters: String, modifiers: NSEvent.ModifierFlags) {
        switch keyCode {
        // Both pairs work whichever edge the Dock is on.
        case kVK_LeftArrow, kVK_UpArrow: self = .previous
        case kVK_RightArrow, kVK_DownArrow: self = .next
        case kVK_Tab: self = modifiers.contains(.shift) ? .previous : .next
        case kVK_Home: self = .first
        case kVK_End: self = .last
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: self = .open
        case kVK_Escape: self = .dismiss
        default:
            guard modifiers.isDisjoint(with: [.command, .control]), !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else { return nil }
            self = .type(characters)
        }
    }
}

/// Finds a tile by typing the start of its name, as in the native Dock. Chinese names answer to
/// their pinyin and its initials ("beiwang" or "bwl" for 备忘录), and to the app's file name.
struct DockTypeSelect {
    /// Pause after which typing starts a new name.
    static let timeout: TimeInterval = 0.9

    private var query = ""
    private var lastTyped: TimeInterval = -.infinity

    mutating func append(_ text: String, at time: TimeInterval) -> String {
        if time - lastTyped > Self.timeout { query = "" }
        query += text
        lastTyped = time
        return query
    }

    mutating func reset() {
        query = ""
        lastTyped = -.infinity
    }

    /// Index of the first entry any of whose names starts with `query`; failing that, one with a
    /// later word that does ("code" for Visual Studio Code).
    static func match(_ query: String, in entries: [[String]]) -> Int? {
        let wanted = normalized(query).replacingOccurrences(of: " ", with: "")
        guard !wanted.isEmpty else { return nil }
        let keys = entries.map { $0.flatMap(searchKeys) }
        return keys.firstIndex { $0.contains { $0.whole.hasPrefix(wanted) || $0.initials.hasPrefix(wanted) } }
            ?? keys.firstIndex { $0.contains { $0.words.contains { $0.hasPrefix(wanted) } } }
    }

    private struct Key {
        let whole: String
        let initials: String
        let words: [String]
    }

    private static func searchKeys(for name: String) -> [Key] {
        var forms = [normalized(name)]
        if let latin = name.applyingTransform(.toLatin, reverse: false) { forms.append(normalized(latin)) }
        return forms.map { form in
            let words = form.split(separator: " ").map(String.init)
            return Key(whole: words.joined(), initials: String(words.compactMap(\.first)), words: words)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
