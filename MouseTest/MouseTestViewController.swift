import UIKit

final class MouseTestViewController: UIViewController, UIGestureRecognizerDelegate {
    private let mouseView = MouseView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let inventoryLabel = UILabel()
    private let gcLabel = UILabel()
    private let uikitLabel = UILabel()
    private let lockLabel = UILabel()
    private let recentLabel = UILabel()
    private let footerLabel = UILabel()

    private var lockRequested = false
    private var relockSuspended = false
    private var relockGeneration = 0
    private var uiTimer: Timer?
    private var pollTick = 0
    private var didStartup = false

    private var hoverLast: CGPoint?
    private var dragLastTranslation = CGPoint.zero
    private var scrollLastTranslation = CGPoint.zero

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersPointerLocked: Bool { lockRequested && !relockSuspended }

    override func loadView() {
        mouseView.backgroundColor = UIColor(red: 0.045, green: 0.055, blue: 0.075, alpha: 1.0)
        view = mouseView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        mouseView.footerLabel = footerLabel
        mouseView.onFooterDirectTap = { [weak self] in
            self?.toggleLockByFinger()
        }
        setupUI()
        installRecognizers()
        MouseCenter.shared.install()
        MouseCenter.shared.onUnexpectedLockLoss = { [weak self] in
            self?.handleUnexpectedLockLoss()
        }
        MouseCenter.shared.pollInventory(force: true, why: "viewDidLoad")
        refreshUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didStartup {
            didStartup = true
            MouseCenter.shared.log("SYS", "view_did_appear", [
                ("scene", MouseCenter.sceneShape(MouseCenter.activeWindowScene())),
                ("bounds", "\(Int(view.bounds.width))x\(Int(view.bounds.height))"),
                ("safeTop", "\(Int(view.safeAreaInsets.top))"),
                ("safeBottom", "\(Int(view.safeAreaInsets.bottom))"),
                ("prefersPointerLocked", lockRequested ? "ON" : "OFF"),
            ])
            MouseCenter.shared.attachAll(why: "startup")
            MouseCenter.shared.pollInventory(force: true, why: "startup")
            MouseCenter.shared.pointerLockCheck(trigger: "startup")
            setNeedsUpdateOfPrefersPointerLocked()
        }
        startTimer()
        refreshUI()
    }

    // MARK: UI

    private func makeLabel(_ font: UIFont, _ color: UIColor) -> UILabel {
        let l = UILabel()
        l.numberOfLines = 0
        l.lineBreakMode = .byTruncatingTail
        l.font = font
        l.textColor = color
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    private func setupUI() {
        titleLabel.text = "MouseTest"
        titleLabel.font = .systemFont(ofSize: 34, weight: .heavy)
        titleLabel.textColor = .white
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.text = "Live GCMouse + UIKit pointer diagnostics — iPad, iPadOS 16+"
        subtitleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        subtitleLabel.textColor = UIColor(white: 0.65, alpha: 1.0)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let main = UIColor(white: 0.93, alpha: 1.0)
        inventoryLabel.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        inventoryLabel.textColor = UIColor(red: 0.70, green: 0.88, blue: 1.0, alpha: 1.0)

        gcLabel.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        gcLabel.textColor = main

        uikitLabel.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        uikitLabel.textColor = main

        lockLabel.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        lockLabel.textColor = UIColor(red: 1.0, green: 0.85, blue: 0.55, alpha: 1.0)

        recentLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        recentLabel.textColor = UIColor(white: 0.78, alpha: 1.0)
        recentLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        recentLabel.setContentHuggingPriority(.defaultLow, for: .vertical)

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, inventoryLabel, gcLabel, uikitLabel, lockLabel, recentLabel])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        footerLabel.text = "FINGER TAP HERE: toggle pointer lock (currently OFF)"
        footerLabel.textAlignment = .center
        footerLabel.font = .systemFont(ofSize: 21, weight: .bold)
        footerLabel.textColor = .white
        footerLabel.backgroundColor = UIColor(red: 0.14, green: 0.21, blue: 0.34, alpha: 1.0)
        footerLabel.layer.cornerRadius = 14
        footerLabel.layer.masksToBounds = true
        footerLabel.layer.borderWidth = 1.5
        footerLabel.layer.borderColor = UIColor(white: 1.0, alpha: 0.25).cgColor
        footerLabel.adjustsFontSizeToFitWidth = true
        footerLabel.minimumScaleFactor = 0.6
        footerLabel.numberOfLines = 1
        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footerLabel)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: footerLabel.topAnchor, constant: -10),
            footerLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            footerLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            footerLabel.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -10),
            footerLabel.heightAnchor.constraint(equalToConstant: 76),
        ])
    }

    private func installRecognizers() {
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover.cancelsTouchesInView = false
        hover.delaysTouchesBegan = false
        hover.delaysTouchesEnded = false
        hover.delegate = self
        mouseView.addGestureRecognizer(hover)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        drag.allowedScrollTypesMask = []
        drag.maximumNumberOfTouches = 1
        drag.cancelsTouchesInView = false
        drag.delaysTouchesBegan = false
        drag.delaysTouchesEnded = false
        drag.delegate = self
        mouseView.addGestureRecognizer(drag)

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.allowedTouchTypes = []
        scroll.allowedScrollTypesMask = [.continuous, .discrete]
        scroll.maximumNumberOfTouches = 1
        scroll.cancelsTouchesInView = false
        scroll.delaysTouchesBegan = false
        scroll.delaysTouchesEnded = false
        scroll.delegate = self
        mouseView.addGestureRecognizer(scroll)
    }

    // MARK: Timer / refresh

    private func startTimer() {
        guard uiTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        uiTimer = timer
    }

    private func tick() {
        pollTick += 1
        if pollTick % 10 == 0 {
            MouseCenter.shared.pollInventory(force: false, why: "poll")
        }
        refreshUI()
    }

    private func refreshUI() {
        inventoryLabel.text = "[ GCMouse inventory ]\n" + MouseCenter.shared.displayInventory()
        gcLabel.text = "[ GCMouse raw input ]\n" + MouseCenter.shared.displayGC()
        uikitLabel.text = "[ UIKit hover / touch / pan ]\n" + MouseCenter.shared.displayUIKit()
        lockLabel.text = "[ Pointer lock ]\n" + MouseCenter.shared.displayLock()
        let lines = EventLog.shared.recentSnapshot()
        recentLabel.text = "[ Recent events (\(lines.count)) ]\n" + (lines.isEmpty ? "(none)" : lines.joined(separator: "\n"))
        if lockRequested {
            footerLabel.text = "FINGER TAP HERE: toggle pointer lock (currently ON)"
            footerLabel.backgroundColor = UIColor(red: 0.45, green: 0.19, blue: 0.10, alpha: 1.0)
        } else {
            footerLabel.text = "FINGER TAP HERE: toggle pointer lock (currently OFF)"
            footerLabel.backgroundColor = UIColor(red: 0.14, green: 0.21, blue: 0.34, alpha: 1.0)
        }
    }

    // MARK: Gesture handlers

    private func stateName(_ s: UIGestureRecognizer.State) -> String {
        switch s {
        case .possible: return "possible"
        case .began: return "began"
        case .changed: return "changed"
        case .ended: return "ended"
        case .cancelled: return "cancelled"
        case .failed: return "failed"
        case .recognized: return "recognized"
        @unknown default: return "unknown"
        }
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        if #available(iOS 16.1, *), g.zOffset > 0 { return } // Apple Pencil hover is not a pointer
        let p = g.location(in: mouseView)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if g.state == .began || g.state == .changed {
            if let last = hoverLast {
                dx = p.x - last.x
                dy = p.y - last.y
            }
            hoverLast = p
        } else {
            hoverLast = nil
        }
        MouseCenter.shared.recordHover(state: stateName(g.state), x: p.x, y: p.y, dx: dx, dy: dy)
    }

    @objc private func handleDrag(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: mouseView)
        let p = g.location(in: mouseView)
        let dx = t.x - dragLastTranslation.x
        let dy = t.y - dragLastTranslation.y
        let state = g.state
        if state == .began || state == .changed {
            dragLastTranslation = t
        } else {
            dragLastTranslation = .zero
        }
        MouseCenter.shared.recordPan(kind: "drag", state: stateName(state), dx: dx, dy: dy, x: p.x, y: p.y, touches: g.numberOfTouches)
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: mouseView)
        let p = g.location(in: mouseView)
        let dx = t.x - scrollLastTranslation.x
        let dy = t.y - scrollLastTranslation.y
        let state = g.state
        if state == .began || state == .changed {
            scrollLastTranslation = t
        } else {
            scrollLastTranslation = .zero
        }
        MouseCenter.shared.recordPan(kind: "scroll", state: stateName(state), dx: dx, dy: dy, x: p.x, y: p.y, touches: g.numberOfTouches)
    }

    // MARK: Gesture delegate

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        return false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        return false
    }

    // MARK: Pointer lock (finger-only toggle)

    private func toggleLockByFinger() {
        relockGeneration += 1
        relockSuspended = false
        lockRequested.toggle()
        let on = lockRequested
        setNeedsUpdateOfPrefersPointerLocked()
        MouseCenter.shared.noteLockRequested(on)
        MouseCenter.shared.log("SYS", "POINTER_LOCK_REQUEST", [
            ("state", on ? "on" : "off"),
            ("trigger", "finger_footer_tap"),
            ("scene", MouseCenter.sceneShape(MouseCenter.activeWindowScene())),
        ])
        refreshUI()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self = self else { return }
            MouseCenter.shared.pointerLockCheck(trigger: "after_request", requested: self.lockRequested)
        }
    }

    // MARK: Esc / unexpected lock-loss relock diagnostics

    /// iPadOS ends pointer lock on a hardware Escape. The app still wants the
    /// lock, so try two ways of asking UIKit for it again and log which one,
    /// if either, is honored. Purely diagnostic for the MouseTest app.
    private func handleUnexpectedLockLoss() {
        relockGeneration += 1
        let gen = relockGeneration
        relockSuspended = false
        MouseCenter.shared.log("SYS", "RELOCK_TEST", [
            ("stage", "detected"),
            ("gen", "\(gen)"),
            ("requested", lockRequested ? "on" : "off"),
            ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
        ])

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self, gen == self.relockGeneration, self.lockRequested else { return }
            let already = MouseCenter.lockIsLocked()
            self.setNeedsUpdateOfPrefersPointerLocked()
            MouseCenter.shared.log("SYS", "RELOCK_TEST", [
                ("stage", "same_true_update"),
                ("gen", "\(gen)"),
                ("locked_before", already ? "true" : "false"),
            ])

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                guard let self = self, gen == self.relockGeneration, self.lockRequested else { return }
                let lockedNow = MouseCenter.lockIsLocked()
                MouseCenter.shared.log("SYS", "RELOCK_TEST", [
                    ("stage", "same_true_result"),
                    ("gen", "\(gen)"),
                    ("locked", lockedNow ? "true" : "false"),
                ])
                if lockedNow { return }

                self.relockSuspended = true
                self.setNeedsUpdateOfPrefersPointerLocked()
                MouseCenter.shared.log("SYS", "RELOCK_TEST", [
                    ("stage", "flip_false"),
                    ("gen", "\(gen)"),
                    ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
                ])

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self = self, gen == self.relockGeneration, self.lockRequested else { return }
                    self.relockSuspended = false
                    self.setNeedsUpdateOfPrefersPointerLocked()
                    MouseCenter.shared.log("SYS", "RELOCK_TEST", [
                        ("stage", "flip_true"),
                        ("gen", "\(gen)"),
                        ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
                    ])

                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                        guard let self = self, gen == self.relockGeneration, self.lockRequested else { return }
                        MouseCenter.shared.log("SYS", "RELOCK_TEST", [
                            ("stage", "flip_result"),
                            ("gen", "\(gen)"),
                            ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
                        ])
                    }
                }
            }
        }
    }
}
