import AppKit

struct PointerSample {
    enum Kind {
        case moved
        case dragged
        case poll
        case buttonUp
    }

    let kind: Kind
    /// Global Cocoa coordinates (origin bottom-left of the primary display).
    let location: CGPoint
    /// Raw device motion; keeps reporting travel even when the pointer is clamped at a screen edge.
    let delta: CGVector?
    let time: TimeInterval
    let isButtonDown: Bool
    /// A drag-and-drop session (files, text…) appears to be in progress.
    let isDraggingContent: Bool
}

/// Observes the pointer system-wide with event monitors, adding short-lived polling only while a
/// mouse button is held (other apps own the events during drag-and-drop). Nothing runs on a timer
/// while the user is idle.
final class PointerTracker {
    var onSample: ((PointerSample) -> Void)?
    /// A mouse-down delivered to another application.
    var onOutsideMouseDown: ((CGPoint) -> Void)?
    /// A key press delivered to another application (requires Accessibility trust).
    var onOutsideKeyDown: (() -> Void)?

    private var monitors: [Any] = []
    private var keyMonitor: Any?
    private var pollTimer: Timer?
    private var dragPasteboardCountAtMouseDown: Int?

    deinit {
        stop()
    }

    func start() {
        guard monitors.isEmpty else { return }

        let motion: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: motion, handler: { [weak self] event in
            self?.handleMotion(event)
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: motion, handler: { [weak self] event in
            self?.handleMotion(event)
            return event
        }) {
            monitors.append(local)
        }

        let buttonsDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: buttonsDown, handler: { [weak self] _ in
            self?.handleButtonDown(isOutside: true)
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: buttonsDown, handler: { [weak self] event in
            self?.handleButtonDown(isOutside: false)
            return event
        }) {
            monitors.append(local)
        }

        let buttonsUp: NSEvent.EventTypeMask = [.leftMouseUp, .rightMouseUp, .otherMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: buttonsUp, handler: { [weak self] _ in
            self?.emit(kind: .buttonUp, delta: nil)
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: buttonsUp, handler: { [weak self] event in
            self?.emit(kind: .buttonUp, delta: nil)
            return event
        }) {
            monitors.append(local)
        }

        updateKeyMonitoring(enabled: true)
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        updateKeyMonitoring(enabled: false)
        stopPolling()
    }

    /// Global key monitoring only works once Accessibility access is granted.
    func updateKeyMonitoring(enabled: Bool) {
        let shouldMonitor = enabled && AXIsProcessTrusted()
        if shouldMonitor, keyMonitor == nil {
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard !event.modifierFlags.contains(.command) else { return }
                self?.onOutsideKeyDown?()
            }
        } else if !shouldMonitor, let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    // MARK: - Event Handling

    private func handleMotion(_ event: NSEvent) {
        let kind: PointerSample.Kind = event.type == .mouseMoved ? .moved : .dragged
        emit(kind: kind, delta: CGVector(dx: event.deltaX, dy: event.deltaY))
    }

    private func handleButtonDown(isOutside: Bool) {
        dragPasteboardCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        startPolling()
        if isOutside {
            onOutsideMouseDown?(NSEvent.mouseLocation)
        }
    }

    private func emit(kind: PointerSample.Kind, delta: CGVector?) {
        let buttonDown = NSEvent.pressedMouseButtons != 0
        let sample = PointerSample(
            kind: kind,
            location: NSEvent.mouseLocation,
            delta: delta,
            time: ProcessInfo.processInfo.systemUptime,
            isButtonDown: buttonDown,
            isDraggingContent: buttonDown && isDragPasteboardFresh
        )
        onSample?(sample)
    }

    private var isDragPasteboardFresh: Bool {
        guard let baseline = dragPasteboardCountAtMouseDown else { return false }
        return NSPasteboard(name: .drag).changeCount != baseline
    }

    // MARK: - Polling While A Button Is Held

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if NSEvent.pressedMouseButtons == 0 {
                self.stopPolling()
                self.emit(kind: .buttonUp, delta: nil)
                return
            }
            self.emit(kind: .poll, delta: nil)
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
