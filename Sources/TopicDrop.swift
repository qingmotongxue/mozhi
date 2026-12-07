import CoreGraphics

struct TopicInsertion: Hashable {
    let target: String
    let placement: Workbook.DropPlacement
    let rootSide: Workbook.RootSide?
}

/// Geometry is captured once per drag, independently of the subtree following the pointer.
struct TopicDropTarget {
    let id: String
    let rect: CGRect
    let direction: MapScene.Direction
    let allowsSiblings: Bool
    let balancedRoot: Bool

    func candidate(at point: CGPoint, unit: CGFloat, previous: TopicInsertion?) -> (TopicInsertion, CGFloat)? {
        let reach = 52 * unit
        guard rect.insetBy(dx: -reach - 5 * unit, dy: -reach - 5 * unit).contains(point) else { return nil }
        let prior = previous?.target == id ? previous : nil
        let vertical = direction.isVertical
        let along = vertical ? point.y : point.x
        let alongMin = vertical ? rect.minY : rect.minX, alongMax = vertical ? rect.maxY : rect.maxX
        let across = vertical ? point.x : point.y
        let low = vertical ? rect.minX : rect.minY, high = vertical ? rect.maxX : rect.maxY
        let middle = (low + high) / 2
        let towardLeft = balancedRoot && abs(point.x - rect.midX) < 4 * unit && prior?.rootSide != nil
            ? prior?.rootSide == .left : point.x < rect.midX
        let side: Workbook.RootSide? = balancedRoot ? (towardLeft ? .left : .right) : nil
        let forward = side.map { $0 == .right } ?? (direction == .right || direction == .down)
        let outside = forward ? along - alongMax : alongMin - along
        let inward = forward ? alongMin - along : along - alongMax
        let edgePlacement: Workbook.DropPlacement = across < middle ? .before : .after
        let band = min((high - low) * 0.23, 8 * unit)
        let hysteresis = min(3 * unit, band / 2)
        let edgeBand = band + (prior?.placement == edgePlacement ? hysteresis : (prior?.placement == .inside ? -hysteresis : 0))
        let edgeDistance = min(across - low, high - across)
        let placement: Workbook.DropPlacement
        let distance: CGFloat
        if rect.contains(point) {
            placement = allowsSiblings && edgeDistance < edgeBand ? edgePlacement : .inside
            distance = -16 * unit
        } else if outside >= 0, outside <= reach + (prior?.placement == .inside ? 5 * unit : 0),
                  edgeDistance >= -(prior?.placement == .inside ? 5 : 2) * unit {
            // Approaching the growing end of a branch means adding a child.
            placement = .inside
            distance = hypot(outside, max(0, -edgeDistance))
        } else if allowsSiblings, edgeDistance <= edgeBand,
                  edgeDistance >= -(prior?.placement == edgePlacement ? 34 : 29) * unit,
                  inward <= 42 * unit, outside <= 9 * unit {
            // The gap extends into the incoming connector, where the pointer often travels.
            placement = edgePlacement
            distance = hypot(max(0, -edgeDistance), max(0, max(inward, outside)))
        } else {
            return nil
        }
        let insertion = TopicInsertion(target: id, placement: placement, rootSide: side)
        return (insertion, distance - (previous == insertion ? 5 * unit : 0))
    }

    // A long topic grabbed near its far end can reach the branch well before the pointer does.
    func edgeContact(with moving: CGRect, pointer: CGPoint, unit: CGFloat, previous: TopicInsertion?) -> (TopicInsertion, CGFloat)? {
        let side: Workbook.RootSide? = balancedRoot ? (moving.midX < rect.midX ? .left : .right) : nil
        let outward = side.map { $0 == .left ? MapScene.Direction.left : .right } ?? direction
        let gap: CGFloat, grip: CGFloat
        switch outward {
        case .right: gap = moving.minX - rect.maxX; grip = pointer.x - moving.minX
        case .left: gap = rect.minX - moving.maxX; grip = moving.maxX - pointer.x
        case .down: gap = moving.minY - rect.maxY; grip = pointer.y - moving.minY
        case .up: gap = rect.minY - moving.maxY; grip = moving.maxY - pointer.y
        }
        let insertion = TopicInsertion(target: id, placement: .inside, rootSide: side)
        let slack: CGFloat = insertion == previous ? 5 * unit : 0
        guard grip > 52 * unit, gap >= -5 * unit - slack, gap <= 12 * unit + slack else { return nil }
        let offset = outward.isVertical ? abs(moving.midX - rect.midX) : abs(moving.midY - rect.midY)
        let half = (outward.isVertical ? rect.width : rect.height) / 2
        guard offset <= half + slack else { return nil }
        // Every direct pointer hit takes precedence over edge contact.
        return (insertion, 128 * unit + abs(gap) + offset - slack)
    }
}
