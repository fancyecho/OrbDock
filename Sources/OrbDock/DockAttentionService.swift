import AppKit
import Combine

/// Which apps are asking for attention, and until when each is shown to be.
///
/// A critical request lasts until the app takes it back. An informational one is over almost as
/// soon as it is made, so every request is shown long enough to be seen.
struct AttentionRequests {
    /// Long enough for the icon to take off: once up, it finishes its hops (see `IconMotion`).
    static let shortest: TimeInterval = 0.6

    private var started: [pid_t: TimeInterval] = [:]
    private var ending: [pid_t: TimeInterval] = [:]

    var apps: Set<pid_t> { Set(started.keys) }
    /// When the next request runs out, if one is about to.
    var nextEnd: TimeInterval? { ending.values.min() }

    mutating func update(_ app: pid_t, wantsAttention: Bool, at now: TimeInterval) {
        if wantsAttention {
            if started[app] == nil { started[app] = now }
            ending[app] = nil
        } else if let start = started[app] {
            ending[app] = start + Self.shortest
            expire(at: now)
        }
    }

    /// The user went to the app: the request has been answered.
    mutating func answer(_ app: pid_t) {
        started[app] = nil
        ending[app] = nil
    }

    mutating func expire(at now: TimeInterval) {
        for (app, end) in ending where end <= now { answer(app) }
    }
}

/// Knows which apps are asking for attention (`NSApp.requestUserAttention`), so OrbDock can bounce
/// their icons.
///
/// LaunchServices announces each request to the system Dock, and to anyone else who listens. It
/// takes no permission and nothing polls, and since the system Dock no longer has to bounce for
/// OrbDock to notice, it can be kept from doing so while it is hidden.
final class DockAttentionService: ObservableObject {
    static let shared = DockAttentionService()

    @Published private(set) var requestingApps: Set<pid_t> = []

    private var requests = AttentionRequests()
    private var subscription: LaunchServicesAttention?
    private var endTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    private init() {}

    func start() {
        guard subscription == nil else { return }
        subscription = LaunchServicesAttention { [weak self] app, wantsAttention in
            guard let self, self.subscription != nil else { return }
            self.requests.update(app, wantsAttention: wantsAttention, at: Self.now)
            self.publish()
        }
        // An app that comes to the front has been answered: stop bouncing it right away.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.requests.answer(app.processIdentifier)
            self.publish()
        }
    }

    func stop() {
        subscription = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        requests = AttentionRequests()
        publish()
    }

    func isRequesting(_ item: DockItem) -> Bool {
        guard !item.isActive, item.isRunning, let pid = item.pid else { return false }
        return requestingApps.contains(pid)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func publish() {
        if requestingApps != requests.apps { requestingApps = requests.apps }
        endTimer?.invalidate()
        endTimer = nil
        guard let end = requests.nextEnd else { return }
        let timer = Timer(timeInterval: max(0, end - Self.now), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.requests.expire(at: Self.now)
            self.publish()
        }
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
    }
}

/// A subscription to LaunchServices' "wants attention" announcements, for as long as it is kept.
/// The functions are private, and looked up at runtime: without them there are no announcements.
private final class LaunchServicesAttention {
    typealias Handler = (_ app: pid_t, _ wantsAttention: Bool) -> Void

    private typealias Receiver = @convention(c) (Int32, CFAbsoluteTime, CFTypeRef?, CFTypeRef?, UnsafeMutableRawPointer?) -> Void
    private typealias Schedule = @convention(c) (Int32, Receiver, UnsafeMutableRawPointer?, CFTypeRef?, CFRunLoop, CFString) -> UnsafeMutableRawPointer?
    private typealias Modify = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafePointer<Int32>?, UInt32, UnsafePointer<Int32>?, CFTypeRef?, CFTypeRef?) -> Int32
    private typealias Unschedule = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias CopyInformation = @convention(c) (Int32, CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?

    private static let currentSession: Int32 = -2
    /// `kLSNotifyApplicationWantsAttentionChanged`.
    private static let wantsAttentionChanged: Int32 = 0x233

    private static let copyInformation = PrivateSymbol.find("_LSCopyApplicationInformationItem", as: CopyInformation.self)
    private static let processIDKey = PrivateSymbol.string("_kLSPIDKey")
    private static let wantsAttentionKey = PrivateSymbol.string("_kLSApplicationDesiresAttentionKey")

    private let handler: Handler
    private var subscription: UnsafeMutableRawPointer?

    init(handler: @escaping Handler) {
        self.handler = handler
        guard let schedule = PrivateSymbol.find("_LSScheduleNotificationFunction", as: Schedule.self),
              let modify = PrivateSymbol.find("_LSModifyNotification", as: Modify.self) else { return }
        let receiver: Receiver = { _, _, information, app, context in
            guard let context, let information = information as? [String: Any], let app else { return }
            Unmanaged<LaunchServicesAttention>.fromOpaque(context).takeUnretainedValue().receive(information, from: app)
        }
        subscription = schedule(
            Self.currentSession, receiver, Unmanaged.passUnretained(self).toOpaque(), nil,
            CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue
        )
        guard let subscription else { return }
        _ = modify(subscription, 1, [Self.wantsAttentionChanged], 0, nil, nil, nil)
    }

    deinit {
        guard let subscription else { return }
        _ = PrivateSymbol.find("_LSUnscheduleNotificationFunction", as: Unschedule.self)?(subscription)
    }

    private func receive(_ information: [String: Any], from app: CFTypeRef) {
        guard let wantsAttentionKey = Self.wantsAttentionKey, let processIDKey = Self.processIDKey,
              let wantsAttention = information[wantsAttentionKey as String] as? Bool,
              let pid = Self.copyInformation?(Self.currentSession, app, processIDKey)?.takeRetainedValue() as? pid_t else { return }
        handler(pid, wantsAttention)
    }
}
