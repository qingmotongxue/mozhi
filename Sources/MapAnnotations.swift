import AppKit

enum CanvasAnnotation: Equatable {
    case boundary(id: String, owner: String)
    case relationship(String)
}

struct AnnotationLabel {
    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let inset: CGFloat = 6
    static let height: CGFloat = 21
    let text: String
    let width: CGFloat

    init(_ title: String) {
        text = String(title.prefix(200)).components(separatedBy: .newlines).joined(separator: " ")
        let measured = (text as NSString).size(withAttributes: [.font: Self.font]).width
        width = min(224, max(22, ceil(measured) + 2 * Self.inset))
    }

    func frame(at point: CGPoint, centered: Bool, scale: CGFloat = 1, limit: CGFloat = .infinity) -> CGRect {
        let w = min(width * scale, limit)
        let h = Self.height * scale
        return CGRect(x: centered ? point.x - w / 2 : point.x,
                      y: centered ? point.y - h / 2 : point.y - h, width: w, height: h)
    }
}

struct RelationshipControls: Equatable {
    var first: CGPoint
    var second: CGPoint

    var data: MapObject {
        [
            "0": ["x": Double(first.x), "y": Double(first.y)],
            "1": ["x": Double(second.x), "y": Double(second.y)]
        ]
    }

    static func point(in record: MapObject, at index: Int) -> CGPoint? {
        let entry: MapObject?
        if let dictionary = record["controlPoints"] as? MapObject {
            entry = dictionary[String(index)] as? MapObject
        } else if let list = record["controlPoints"] as? [MapObject], list.indices.contains(index) {
            entry = list[index]
        } else {
            entry = nil
        }
        guard let x = (entry?["x"] as? NSNumber)?.doubleValue,
              let y = (entry?["y"] as? NSNumber)?.doubleValue, x.isFinite, y.isFinite,
              abs(x) < 100_000, abs(y) < 100_000 else { return nil }
        return CGPoint(x: x, y: y)
    }
}

struct RelationshipCurve {
    let controls: RelationshipControls
    let start: CGPoint
    let end: CGPoint
    let first: CGPoint
    let second: CGPoint

    init(record: MapObject, from: MapScene.Node, to: MapScene.Node, edited: RelationshipControls? = nil) {
        let a = CGPoint(x: from.rect.midX, y: from.rect.midY)
        let b = CGPoint(x: to.rect.midX, y: to.rect.midY)
        let dx = b.x - a.x, dy = b.y - a.y
        let defaults: RelationshipControls
        if abs(dx) < 38 {
            let bulge = max(65, min(160, abs(dy) * 0.63 + 40)) * (from.direction == .left ? -1 : 1)
            defaults = RelationshipControls(first: CGPoint(x: bulge, y: dy * 0.19),
                                             second: CGPoint(x: bulge, y: -dy * 0.19))
        } else {
            let lift = max(58, min(138, abs(dx) * 0.19 + 22))
            defaults = RelationshipControls(first: CGPoint(x: dx * 0.23, y: -lift + min(0, dy) * 0.36),
                                             second: CGPoint(x: -dx * 0.23, y: -lift - max(0, dy) * 0.36))
        }
        let resolved = edited ?? RelationshipControls(
            first: RelationshipControls.point(in: record, at: 0) ?? defaults.first,
            second: RelationshipControls.point(in: record, at: 1) ?? defaults.second
        )
        controls = resolved
        start = Self.anchor(in: from.rect, toward: resolved.first)
        end = Self.anchor(in: to.rect, toward: resolved.second)
        first = CGPoint(x: a.x + resolved.first.x, y: a.y + resolved.first.y)
        second = CGPoint(x: b.x + resolved.second.x, y: b.y + resolved.second.y)
    }

    var path: NSBezierPath {
        let path = NSBezierPath()
        path.move(to: start)
        path.curve(to: end, controlPoint1: first, controlPoint2: second)
        return path
    }

    func point(at t: CGFloat) -> CGPoint {
        let s = 1 - t
        let weights = (s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t)
        return CGPoint(x: start.x * weights.0 + first.x * weights.1 + second.x * weights.2 + end.x * weights.3,
                       y: start.y * weights.0 + first.y * weights.1 + second.y * weights.2 + end.y * weights.3)
    }

    func touches(_ position: CGPoint, within radius: CGFloat) -> Bool {
        guard path.controlPointBounds.insetBy(dx: -radius, dy: -radius).contains(position) else { return false }
        var previous = start
        for step in 1...28 {
            let next = point(at: CGFloat(step) / 28)
            let dx = next.x - previous.x, dy = next.y - previous.y
            let segmentLength = dx * dx + dy * dy
            let fraction = min(1, max(0, ((position.x - previous.x) * dx + (position.y - previous.y) * dy) /
                max(0.001, segmentLength)))
            if hypot(position.x - previous.x - dx * fraction, position.y - previous.y - dy * fraction) <= radius {
                return true
            }
            previous = next
        }
        return false
    }

    private static func anchor(in rect: CGRect, toward vector: CGPoint) -> CGPoint {
        let halfWidth = rect.width / 2, halfHeight = rect.height / 2
        let scale = max(0.001, abs(vector.x) / max(1, halfWidth), abs(vector.y) / max(1, halfHeight))
        return CGPoint(x: rect.midX + vector.x / scale, y: rect.midY + vector.y / scale)
    }
}
