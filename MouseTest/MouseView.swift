import UIKit

/// Root view. Logs non-direct touches (indirect pointer / pencil) with the
/// event's buttonMask. Direct finger touches are never logged; a direct tap
/// that starts and ends inside the footer toggles pointer lock instead.
final class MouseView: UIView {
    weak var footerLabel: UIView?
    var onFooterDirectTap: (() -> Void)?
    private var footerTouches = Set<ObjectIdentifier>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isMultipleTouchEnabled = true
    }

    private func inFooter(_ point: CGPoint) -> Bool {
        guard let footer = footerLabel else { return false }
        let rect = footer.convert(footer.bounds, to: self)
        return rect.contains(point)
    }

    private static func typeName(_ t: UITouch.TouchType) -> String {
        switch t {
        case .direct: return "direct"
        case .indirect: return "indirect"
        case .pencil: return "pencil"
        case .indirectPointer: return "indirectPointer"
        @unknown default: return "unknown\(t.rawValue)"
        }
    }

    private func logTouch(_ phase: String, _ touch: UITouch, _ event: UIEvent?) {
        guard let event = event else { return }
        let p = touch.preciseLocation(in: self)
        MouseCenter.shared.recordTouch(
            phase: phase,
            touchType: MouseView.typeName(touch.type),
            typeRaw: touch.type.rawValue,
            buttonMask: event.buttonMask.rawValue,
            x: p.x,
            y: p.y,
            tapCount: touch.tapCount
        )
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .direct {
                if inFooter(t.location(in: self)) {
                    footerTouches.insert(ObjectIdentifier(t))
                }
                continue
            }
            logTouch("began", t, event)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type != .direct {
            logTouch("moved", t, event)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .direct {
                let id = ObjectIdentifier(t)
                if footerTouches.remove(id) != nil, inFooter(t.location(in: self)) {
                    onFooterDirectTap?()
                }
                continue
            }
            logTouch("ended", t, event)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .direct {
                footerTouches.remove(ObjectIdentifier(t))
                continue
            }
            logTouch("cancelled", t, event)
        }
    }
}
