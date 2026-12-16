import Foundation
import UIKit
import GameController

/// Central state + logging for GCMouse, UIKit pointer events, and pointer lock.
/// GameController handler callbacks arrive on `gcQueue`; UIKit/scene callbacks
/// arrive on the main thread. Shared counters are guarded by `lock`.
final class MouseCenter {
    static let shared = MouseCenter()

    static let gcQueue = DispatchQueue(label: "com.familypc.mousetest.gc", qos: .userInteractive)

    private let lock = NSLock()
    private var installed = false

    // Main-thread attachment bookkeeping.
    private var attached = Set<ObjectIdentifier>()

    // GCMouse stats.
    private var gcMoveCount = 0
    private var gcLastDX: Float = 0
    private var gcLastDY: Float = 0
    private var gcButtonCounts: [String: Int] = [:]
    private var gcPressed = Set<String>()
    private var gcScrollCount = 0
    private var gcLastScrollX: Float = 0
    private var gcLastScrollY: Float = 0
    private var gcScrollAccumX: Float = 0
    private var gcScrollAccumY: Float = 0

    // UIKit stats.
    private var hoverCount = 0
    private var hoverState = "none"
    private var hoverX: CGFloat = 0
    private var hoverY: CGFloat = 0
    private var hoverDX: CGFloat = 0
    private var hoverDY: CGFloat = 0
    private var touchCount = 0
    private var touchLastPhase = "-"
    private var touchLastType = "-"
    private var touchLastMask = 0
    private var touchLastX: CGFloat = 0
    private var touchLastY: CGFloat = 0
    private var dragPanCount = 0
    private var dragPanState = "-"
    private var dragPanDX: CGFloat = 0
    private var dragPanDY: CGFloat = 0
    private var scrollPanCount = 0
    private var scrollPanState = "-"
    private var scrollPanDX: CGFloat = 0
    private var scrollPanDY: CGFloat = 0

    // GCMouse inventory.
    private var inventorySignature = ""
    private var invCount = 0
    private var invVendor = "-"
    private var invProduct = "-"
    private var invHasInput = false
    private var invRight = false
    private var invMiddle = false
    private var invAux = 0
    private var invCurrent = false

    // Pointer lock.
    private var lockRequested = false
    private var lockSystem = false
    private var lockChanges = 0

    /// Called on the main thread when a granted system pointer lock ends while
    /// the test app is still requesting it (for example after a hardware Esc).
    var onUnexpectedLockLoss: (() -> Void)?

    private init() {}

    // MARK: formatting helpers

    static func f(_ v: Float) -> String { String(format: "%.3f", v) }
    static func f(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }

    static func vendor(_ mouse: GCMouse?) -> String {
        guard let mouse = mouse else { return "-" }
        if let v = mouse.vendorName, !v.isEmpty { return v }
        let p = mouse.productCategory
        return p.isEmpty ? "unknown" : p
    }

    func log(_ src: String, _ type: String, _ fields: [(String, String)] = [], sync: Bool = true) {
        EventLog.shared.log(src: src, type: type, fields: fields, sync: sync)
    }

    // MARK: window scene helpers (main thread)

    static func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    static func lockIsLocked() -> Bool {
        activeWindowScene()?.pointerLockState?.isLocked ?? false
    }

    static func sceneShape(_ scene: UIWindowScene?) -> String {
        guard let scene = scene else { return "no_scene" }
        let s = scene.coordinateSpace.bounds.size
        let full = scene.screen.bounds.size
        let fills = (abs(s.width - full.width) < 1 && abs(s.height - full.height) < 1)
            || (abs(s.width - full.height) < 1 && abs(s.height - full.width) < 1)
        return "\(Int(s.width))x\(Int(s.height))_scene_\(Int(full.width))x\(Int(full.height))_screen_\(fills ? "full" : "window")"
    }

    // MARK: install / notifications

    func install() {
        guard !installed else { return }
        installed = true

        let info = Bundle.main.infoDictionary
        log("SYS", "session_start", [
            ("app", info?["CFBundleShortVersionString"] as? String ?? "?"),
            ("build", info?["CFBundleVersion"] as? String ?? "?"),
            ("bundle", Bundle.main.bundleIdentifier ?? "?"),
            ("os", "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"),
            ("model", UIDevice.current.model),
            ("idiom", "\(UIDevice.current.userInterfaceIdiom.rawValue)"),
            ("pid", "\(ProcessInfo.processInfo.processIdentifier)"),
            ("log", EventLog.shared.fileURL.path),
        ])

        let nc = NotificationCenter.default

        nc.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] n in
            guard let self = self else { return }
            let mouse = n.object as? GCMouse
            self.log("GC", "GCMouseDidConnect", [
                ("vendor", Self.vendor(mouse)),
                ("count", "\(GCMouse.mice().count)"),
            ])
            self.attachAll(why: "connect")
            self.pollInventory(force: true, why: "connect")
        }

        nc.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] n in
            guard let self = self else { return }
            let mouse = n.object as? GCMouse
            if let mouse = mouse {
                self.attached.remove(ObjectIdentifier(mouse))
            }
            self.clearHeldButtons()
            self.log("GC", "GCMouseDidDisconnect", [
                ("vendor", Self.vendor(mouse)),
                ("count", "\(GCMouse.mice().count)"),
            ])
            self.pollInventory(force: true, why: "disconnect")
        }

        nc.addObserver(forName: .GCMouseDidBecomeCurrent, object: nil, queue: .main) { [weak self] n in
            guard let self = self else { return }
            let mouse = n.object as? GCMouse
            self.log("GC", "GCMouseDidBecomeCurrent", [
                ("vendor", Self.vendor(mouse)),
                ("count", "\(GCMouse.mice().count)"),
            ])
            self.attachAll(why: "became_current")
            self.pollInventory(force: true, why: "became_current")
        }

        nc.addObserver(forName: UIPointerLockState.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pointerLockNotification()
        }
    }

    private func clearHeldButtons() {
        lock.lock()
        gcPressed.removeAll()
        lock.unlock()
    }

    // MARK: GCMouse inventory + attachment

    func pollInventory(force: Bool = false, why: String = "poll") {
        let mice = GCMouse.mice()
        let cur = GCMouse.current
        let target = cur ?? mice.first
        let input = target?.mouseInput
        let count = mice.count
        let vendor = Self.vendor(target)
        let product = target?.productCategory ?? "-"
        let hasInput = input != nil
        let right = input?.rightButton != nil
        let middle = input?.middleButton != nil
        let aux = input?.auxiliaryButtons?.count ?? 0
        let currentPresent = cur != nil
        let sig = "count=\(count)|cur=\(currentPresent)|vendor=\(vendor)|product=\(product)|input=\(hasInput)|right=\(right)|middle=\(middle)|aux=\(aux)"

        lock.lock()
        let changed = sig != inventorySignature
        inventorySignature = sig
        invCount = count
        invVendor = vendor
        invProduct = product
        invHasInput = hasInput
        invRight = right
        invMiddle = middle
        invAux = aux
        invCurrent = currentPresent
        lock.unlock()

        if force || changed {
            let vendors = mice.map { Self.vendor($0) }.joined(separator: ",")
            log("GC", "inventory", [
                ("why", why),
                ("count", "\(count)"),
                ("current", currentPresent ? "yes" : "no"),
                ("vendor", vendor),
                ("product", product),
                ("mouseInput", hasInput ? "yes" : "no"),
                ("right", right ? "yes" : "no"),
                ("middle", middle ? "yes" : "no"),
                ("aux", "\(aux)"),
                ("miceVendors", vendors.isEmpty ? "-" : vendors),
            ])
        }
    }

    /// Attach to both GCMouse routes: `GCMouse.mice()` and `GCMouse.current`.
    func attachAll(why: String) {
        var seen = Set<ObjectIdentifier>()
        for mouse in GCMouse.mice() {
            seen.insert(ObjectIdentifier(mouse))
            attach(mouse, why: why)
        }
        if let cur = GCMouse.current, !seen.contains(ObjectIdentifier(cur)) {
            attach(cur, why: "\(why)/current")
        }
    }

    private func attach(_ mouse: GCMouse, why: String) {
        let id = ObjectIdentifier(mouse)
        let fresh = attached.insert(id).inserted
        guard let m = mouse.mouseInput else {
            if fresh {
                log("GC", "attach", [
                    ("vendor", Self.vendor(mouse)),
                    ("product", mouse.productCategory),
                    ("why", why),
                    ("mouseInput", "nil"),
                    ("current", GCMouse.current === mouse ? "yes" : "no"),
                ])
            }
            return
        }

        mouse.handlerQueue = Self.gcQueue
        m.mouseMovedHandler = { [weak self] _, dx, dy in
            self?.gcMoved(dx: dx, dy: dy)
        }
        m.leftButton.pressedChangedHandler = { [weak self] _, value, pressed in
            self?.gcButton(name: "left", pressed: pressed, value: value)
        }
        m.rightButton?.pressedChangedHandler = { [weak self] _, value, pressed in
            self?.gcButton(name: "right", pressed: pressed, value: value)
        }
        m.middleButton?.pressedChangedHandler = { [weak self] _, value, pressed in
            self?.gcButton(name: "middle", pressed: pressed, value: value)
        }
        for (i, button) in (m.auxiliaryButtons ?? []).enumerated() {
            button.pressedChangedHandler = { [weak self] _, value, pressed in
                self?.gcButton(name: "aux\(i)", pressed: pressed, value: value)
            }
        }
        m.scroll.valueChangedHandler = { [weak self] _, x, y in
            self?.gcScroll(x: x, y: y)
        }

        if fresh {
            log("GC", "attach", [
                ("vendor", Self.vendor(mouse)),
                ("product", mouse.productCategory),
                ("why", why),
                ("mouseInput", "ok"),
                ("current", GCMouse.current === mouse ? "yes" : "no"),
                ("right", m.rightButton != nil ? "yes" : "no"),
                ("middle", m.middleButton != nil ? "yes" : "no"),
                ("aux", "\(m.auxiliaryButtons?.count ?? 0)"),
                ("handlerQueue", "gc"),
            ])
        }
    }

    // MARK: GCMouse callbacks (gcQueue)

    private func gcMoved(dx: Float, dy: Float) {
        lock.lock()
        gcMoveCount += 1
        let n = gcMoveCount
        gcLastDX = dx
        gcLastDY = dy
        lock.unlock()
        EventLog.shared.log(src: "GC", type: "move", fields: [
            ("dx", Self.f(dx)),
            ("dy", Self.f(dy)),
            ("n", "\(n)"),
        ], sync: false)
    }

    private func gcButton(name: String, pressed: Bool, value: Float) {
        lock.lock()
        let downKey = "\(name).down"
        let upKey = "\(name).up"
        if pressed {
            gcButtonCounts[downKey, default: 0] += 1
            gcPressed.insert(name)
        } else {
            gcButtonCounts[upKey, default: 0] += 1
            gcPressed.remove(name)
        }
        let down = gcButtonCounts[downKey] ?? 0
        let up = gcButtonCounts[upKey] ?? 0
        let held = gcPressed.sorted().joined(separator: ",")
        let totalDown = gcButtonCounts.filter { $0.key.hasSuffix(".down") }.values.reduce(0, +)
        let totalUp = gcButtonCounts.filter { $0.key.hasSuffix(".up") }.values.reduce(0, +)
        lock.unlock()
        EventLog.shared.log(src: "GC", type: "button", fields: [
            ("button", name),
            ("pressed", pressed ? "1" : "0"),
            ("value", Self.f(value)),
            ("down", "\(down)"),
            ("up", "\(up)"),
            ("totalDown", "\(totalDown)"),
            ("totalUp", "\(totalUp)"),
            ("held", held.isEmpty ? "-" : held),
        ], sync: true)
    }

    private func gcScroll(x: Float, y: Float) {
        lock.lock()
        gcScrollCount += 1
        let n = gcScrollCount
        gcLastScrollX = x
        gcLastScrollY = y
        gcScrollAccumX += x
        gcScrollAccumY += y
        let ax = gcScrollAccumX
        let ay = gcScrollAccumY
        lock.unlock()
        EventLog.shared.log(src: "GC", type: "scroll", fields: [
            ("dx", Self.f(x)),
            ("dy", Self.f(y)),
            ("ax", Self.f(ax)),
            ("ay", Self.f(ay)),
            ("n", "\(n)"),
        ], sync: false)
    }

    // MARK: UIKit callbacks (main thread)

    func recordHover(state: String, x: CGFloat, y: CGFloat, dx: CGFloat, dy: CGFloat) {
        lock.lock()
        hoverCount += 1
        let n = hoverCount
        hoverState = state
        hoverX = x
        hoverY = y
        hoverDX = dx
        hoverDY = dy
        lock.unlock()
        EventLog.shared.log(src: "UIKIT", type: "hover", fields: [
            ("state", state),
            ("x", Self.f(x)),
            ("y", Self.f(y)),
            ("dx", Self.f(dx)),
            ("dy", Self.f(dy)),
            ("n", "\(n)"),
        ], sync: state != "changed")
    }

    func recordTouch(phase: String, touchType: String, typeRaw: Int, buttonMask: Int, x: CGFloat, y: CGFloat, tapCount: Int) {
        lock.lock()
        touchCount += 1
        let n = touchCount
        touchLastPhase = phase
        touchLastType = touchType
        touchLastMask = buttonMask
        touchLastX = x
        touchLastY = y
        lock.unlock()
        EventLog.shared.log(src: "UIKIT", type: "touch_\(phase)", fields: [
            ("touchType", touchType),
            ("typeRaw", "\(typeRaw)"),
            ("buttons", "\(buttonMask)"),
            ("buttonMask", "\(buttonMask)"),
            ("x", Self.f(x)),
            ("y", Self.f(y)),
            ("tapCount", "\(tapCount)"),
            ("n", "\(n)"),
        ], sync: phase != "moved")
    }

    func recordPan(kind: String, state: String, dx: CGFloat, dy: CGFloat, x: CGFloat, y: CGFloat, touches: Int) {
        lock.lock()
        let n: Int
        if kind == "drag" {
            dragPanCount += 1
            n = dragPanCount
            dragPanState = state
            dragPanDX = dx
            dragPanDY = dy
        } else {
            scrollPanCount += 1
            n = scrollPanCount
            scrollPanState = state
            scrollPanDX = dx
            scrollPanDY = dy
        }
        lock.unlock()
        let type = kind == "drag" ? "pan_indirect" : "pan_scroll"
        EventLog.shared.log(src: "UIKIT", type: type, fields: [
            ("state", state),
            ("dx", Self.f(dx)),
            ("dy", Self.f(dy)),
            ("x", Self.f(x)),
            ("y", Self.f(y)),
            ("touches", "\(touches)"),
            ("n", "\(n)"),
        ], sync: state != "changed")
    }

    // MARK: Pointer lock

    func noteLockRequested(_ on: Bool) {
        lock.lock()
        lockRequested = on
        lock.unlock()
    }

    func pointerLockNotification() {
        let locked = Self.lockIsLocked()
        lock.lock()
        let wasLocked = lockSystem
        lockSystem = locked
        lockChanges += 1
        let changes = lockChanges
        let requested = lockRequested
        lock.unlock()
        log("SYS", "POINTER_LOCK_CHANGE", [
            ("locked", locked ? "true" : "false"),
            ("requested", requested ? "on" : "off"),
            ("changes", "\(changes)"),
            ("trigger", "notification"),
            ("scene", Self.sceneShape(Self.activeWindowScene())),
        ])
        if wasLocked && !locked && requested {
            onUnexpectedLockLoss?()
        }
    }

    func pointerLockCheck(trigger: String, requested: Bool? = nil) {
        let locked = Self.lockIsLocked()
        lock.lock()
        let prev = lockSystem
        lockSystem = locked
        let req = requested ?? lockRequested
        lock.unlock()
        if locked != prev {
            lock.lock()
            lockChanges += 1
            let changes = lockChanges
            lock.unlock()
            log("SYS", "POINTER_LOCK_CHANGE", [
                ("locked", locked ? "true" : "false"),
                ("requested", req ? "on" : "off"),
                ("changes", "\(changes)"),
                ("trigger", trigger),
                ("scene", Self.sceneShape(Self.activeWindowScene())),
            ])
        } else {
            let result: String
            if req {
                result = locked ? "granted" : "refused"
            } else {
                result = locked ? "still_locked" : "ended"
            }
            log("SYS", "POINTER_LOCK_RESULT", [
                ("requested", req ? "on" : "off"),
                ("locked", locked ? "true" : "false"),
                ("result", result),
                ("trigger", trigger),
                ("scene", Self.sceneShape(Self.activeWindowScene())),
            ])
        }
    }

    // MARK: On-screen text

    func displayInventory() -> String {
        lock.lock()
        let s = "GCMouse.mice().count = \(invCount)   GCMouse.current = \(invCurrent ? "present" : "nil")\n"
            + "vendor = \"\(invVendor)\"   product = \"\(invProduct)\"\n"
            + "mouseInput = \(invHasInput ? "present" : "nil")   right = \(invRight ? "yes" : "no")   middle = \(invMiddle ? "yes" : "no")   aux = \(invAux)"
        lock.unlock()
        return s
    }

    private static func pair(_ name: String, _ counts: [String: Int]) -> String {
        "\(name) \(counts["\(name).down"] ?? 0)/\(counts["\(name).up"] ?? 0)"
    }

    func displayGC() -> String {
        lock.lock()
        let move = "moved: n=\(gcMoveCount)  last dx=\(Self.f(gcLastDX)) dy=\(Self.f(gcLastDY))"
        let buttons = "buttons (down/up): " + Self.pair("left", gcButtonCounts) + "  " + Self.pair("right", gcButtonCounts) + "  " + Self.pair("middle", gcButtonCounts) + "  " + Self.pair("aux0", gcButtonCounts) + "  " + Self.pair("aux1", gcButtonCounts)
        let scroll = "scroll: n=\(gcScrollCount)  last dx=\(Self.f(gcLastScrollX)) dy=\(Self.f(gcLastScrollY))  sum dx=\(Self.f(gcScrollAccumX)) dy=\(Self.f(gcScrollAccumY))"
        let held = gcPressed.sorted().joined(separator: ",")
        lock.unlock()
        return "\(move)\n\(buttons)\n\(scroll)\nheld: \(held.isEmpty ? "-" : held)"
    }

    func displayUIKit() -> String {
        lock.lock()
        let s = "hover: n=\(hoverCount) state=\(hoverState) x=\(Self.f(hoverX)) y=\(Self.f(hoverY)) d=(\(Self.f(hoverDX)),\(Self.f(hoverDY)))\n"
            + "touch (indirect ptr/pencil): n=\(touchCount) last=\(touchLastPhase) type=\(touchLastType) buttonMask=\(touchLastMask) x=\(Self.f(touchLastX)) y=\(Self.f(touchLastY))\n"
            + "drag pan [.indirectPointer]: n=\(dragPanCount) state=\(dragPanState) d=(\(Self.f(dragPanDX)),\(Self.f(dragPanDY)))\n"
            + "scroll pan [scroll only]: n=\(scrollPanCount) state=\(scrollPanState) d=(\(Self.f(scrollPanDX)),\(Self.f(scrollPanDY)))"
        lock.unlock()
        return s
    }

    func displayLock() -> String {
        lock.lock()
        let req = lockRequested
        let changes = lockChanges
        lock.unlock()
        let locked = Self.lockIsLocked()
        return "requested (prefersPointerLocked) = \(req ? "ON" : "OFF")\n"
            + "windowScene.pointerLockState?.isLocked = \(locked ? "true" : "false")\n"
            + "UIPointerLockState.didChangeNotification count = \(changes)"
    }
}
