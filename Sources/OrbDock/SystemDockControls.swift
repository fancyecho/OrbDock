import CoreGraphics
import Foundation

/// The system Dock's own live controls: the calls System Settings makes when you move its sliders.
/// They take effect at once, so the Dock never has to be restarted (which blinks every window and
/// drops out of Mission Control).
///
/// These `CoreDock` functions are private, so they are looked up at runtime. If any is missing,
/// `system` is nil and `SystemDockManager` falls back to writing preferences and restarting the Dock.
struct SystemDockControls {
    static let system = SystemDockControls()

    private typealias SetFlag = @convention(c) (Bool) -> Void
    private typealias SetTileSize = @convention(c) (Float, Int32) -> Void
    private typealias SetPreferences = @convention(c) (CFDictionary) -> Int32
    private typealias SetOrientation = @convention(c) (Int32, Int32) -> Void
    private typealias GetFrame = @convention(c) (UnsafeMutablePointer<CGRect>) -> Void
    private typealias SendNotification = @convention(c) (CFString, Int32) -> Int32

    private let autohide: SetFlag
    private let magnification: SetFlag
    private let tileSize: SetTileSize
    private let preferences: SetPreferences
    private let orientation: SetOrientation
    private let getFrame: GetFrame
    private let notify: SendNotification

    private init?() {
        guard let autohide = PrivateSymbol.find("CoreDockSetAutoHideEnabled", as: SetFlag.self),
              let magnification = PrivateSymbol.find("CoreDockSetMagnificationEnabled", as: SetFlag.self),
              let tileSize = PrivateSymbol.find("CoreDockSetTileSize", as: SetTileSize.self),
              let preferences = PrivateSymbol.find("CoreDockSetPreferences", as: SetPreferences.self),
              let orientation = PrivateSymbol.find("CoreDockSetOrientationAndPinning", as: SetOrientation.self),
              let getFrame = PrivateSymbol.find("CoreDockGetRect", as: GetFrame.self),
              let notify = PrivateSymbol.find("CoreDockSendNotification", as: SendNotification.self) else { return nil }
        self.autohide = autohide
        self.magnification = magnification
        self.tileSize = tileSize
        self.preferences = preferences
        self.orientation = orientation
        self.getFrame = getFrame
        self.notify = notify
    }

    func setAutohide(_ enabled: Bool) { autohide(enabled) }

    func setMagnification(_ enabled: Bool) { magnification(enabled) }

    func setAutohideDelay(_ seconds: Double) {
        _ = preferences(["autohideDelay": seconds] as CFDictionary)
    }

    func setEdge(_ edge: DockEdge) {
        let place: Int32
        switch edge {
        case .bottom: place = 2
        case .left: place = 3
        case .right: place = 4
        }
        orientation(place, 0) // 0: leave where along the edge it sits.
    }

    /// The Dock comes on screen while its size is being dragged, and only a second call, marked as
    /// the end of the drag, lets it go again.
    func setTileSize(_ points: Double) {
        let fraction = Self.tileFraction(points)
        tileSize(fraction, 0)
        tileSize(fraction, 1)
    }

    /// The size slider runs from 16 pt (0) to 128 pt (1), but the Dock doesn't stop at its ends.
    /// It rounds down, so aim a little above the size that is wanted.
    static func tileFraction(_ points: Double) -> Float {
        Float((points + 0.2 - 16) / 112)
    }

    /// Where the Dock is, or where it would come up while it is hidden (origin at the top left of
    /// the primary display).
    var frame: CGRect {
        var frame = CGRect.zero
        getFrame(&frame)
        return frame
    }

    /// Mission Control and App Exposé, which this closes when either is open (and opens when not).
    func toggleMissionControl() {
        _ = notify("com.apple.expose.awake" as CFString, 0)
    }

    /// What the Dock uses for values that aren't set.
    enum Default {
        static let autohideDelay = 0.15
        static var tileSize: Double { CGDisplayBounds(CGMainDisplayID()).height <= 800 ? 52 : 64 }
    }
}

/// Functions macOS has but doesn't declare, looked up in the frameworks already loaded.
enum PrivateSymbol {
    static func find<Function>(_ name: String, as type: Function.Type) -> Function? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    static func string(_ name: String) -> CFString? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)?.assumingMemoryBound(to: CFString.self).pointee
    }
}
