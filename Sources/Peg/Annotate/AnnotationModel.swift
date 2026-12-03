import AppKit

enum AnnotationTool: Int, CaseIterable {
    // Raw values 0...7 are persisted in SessionStore JSON; keep them stable
    // and append new cases at the end.
    case rect = 0
    case ellipse = 1
    case arrow = 2
    case pen = 3
    case marker = 4
    case text = 5
    case mosaic = 6
    case blur = 7
    case number = 8

    /// Display & digit-hotkey order in the toolbar.
    static let toolbarOrder: [AnnotationTool] = [
        .rect, .ellipse, .arrow, .pen, .marker, .text, .number, .mosaic, .blur
    ]

    var symbol: String {
        switch self {
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil"
        case .marker: return "highlighter"
        case .text: return "textformat"
        case .number: return "1.circle"
        case .mosaic: return "square.grid.3x3"
        case .blur: return "camera.filters"
        }
    }

    /// Single-letter shortcut inside the markup bar. `d` (Draw) is used for the
    /// pen so `p` stays exclusively bound to Pin.
    var key: String {
        switch self {
        case .rect: return "r"
        case .ellipse: return "o"
        case .arrow: return "a"
        case .pen: return "d"
        case .marker: return "h"
        case .text: return "t"
        case .number: return "n"
        case .mosaic: return "m"
        case .blur: return "b"
        }
    }

    /// Letters first, then digits 1–9 in toolbar order so both work.
    static func tool(forKey key: String) -> AnnotationTool? {
        let lower = key.lowercased()
        if let letter = toolbarOrder.first(where: { $0.key == lower }) { return letter }
        guard let digit = Int(lower), digit >= 1, digit <= toolbarOrder.count else { return nil }
        return toolbarOrder[digit - 1]
    }

    var title: String {
        switch self {
        case .rect: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .marker: return "荧光笔"
        case .text: return "文字"
        case .number: return "序号"
        case .mosaic: return "马赛克"
        case .blur: return "模糊"
        }
    }
}

/// One mark on the image. Coordinates are top-left origin in either view points
/// (during inline snip) or image pixels (during flattening / standalone editor).
struct AnnotationShape {
    var id: UUID = UUID()
    var tool: AnnotationTool
    var color: NSColor
    var lineWidth: CGFloat
    var start: CGPoint = .zero
    var end: CGPoint = .zero
    var points: [CGPoint] = []
    var text: String = ""
    var fontSize: CGFloat = 0
    /// Wrapping width for captions so live editing, preview, and flattened output match.
    var textWidth: CGFloat = 0
    /// Badge number for `.number` step markers (1, 2, 3…).
    var number: Int = 1

    /// Diameter of a numbered step badge in the shape's coordinate space.
    var numberDiameter: CGFloat {
        max(24, 18 + lineWidth * 3)
    }

    /// Re-express a shape drawn in one coordinate system in another: used to
    /// turn marks made on the frozen screen into marks on the cropped bitmap.
    func transformed(scale: CGFloat, offset: CGPoint) -> AnnotationShape {
        var copy = self
        func map(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - offset.x) * scale, y: (point.y - offset.y) * scale)
        }
        copy.start = map(start)
        copy.end = map(end)
        copy.points = points.map(map)
        copy.lineWidth = lineWidth * scale
        copy.fontSize = fontSize * scale
        copy.textWidth = textWidth * scale
        return copy
    }

    var rect: CGRect {
        if tool == .number {
            let d = numberDiameter
            return CGRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d)
        }
        let box = CGRect(x: min(start.x, end.x),
                         y: min(start.y, end.y),
                         width: abs(start.x - end.x),
                         height: abs(start.y - end.y))
        // Freehand strokes carry their extent in `points`; start/end are unused
        // there, so unioning them would drag the box back to (0, 0).
        guard !points.isEmpty else { return box }
        var minX = points[0].x, maxX = points[0].x
        var minY = points[0].y, maxY = points[0].y
        for p in points {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Too small to keep (a stray click).
    var isDegenerate: Bool {
        switch tool {
        case .text:
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .number:
            return false
        case .pen, .marker:
            // A single tap is a deliberate dot, not an accident.
            return points.isEmpty
        case .arrow:
            // Purely horizontal or vertical arrows have width or height near 0;
            // check Euclidean length rather than axis-aligned dimensions.
            return hypot(end.x - start.x, end.y - start.y) < 4
        case .rect, .ellipse, .mosaic, .blur:
            let bounds = rect
            return bounds.width < 3 || bounds.height < 3
        }
    }

    /// Shift-constrained end point: square for rect, circle for ellipse,
    /// 45° angle increments for arrows.
    static func constrainedEnd(from start: CGPoint, to end: CGPoint, tool: AnnotationTool) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        switch tool {
        case .rect, .ellipse, .mosaic, .blur:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx >= 0 ? side : -side),
                           y: start.y + (dy >= 0 ? side : -side))
        case .arrow:
            let length = hypot(dx, dy)
            guard length > 0 else { return end }
            let angle = atan2(dy, dx)
            let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: start.x + cos(snapped) * length,
                           y: start.y + sin(snapped) * length)
        default:
            return end
        }
    }

    /// Accurate hit-testing in the shape's coordinate space. Hollow rects and
    /// ellipses only hit near their stroke so clicking empty interior space can
    /// still drag the selection or hit marks inside.
    func hitTest(_ point: CGPoint, textBounds: CGRect? = nil, tolerance extra: CGFloat = 6) -> Bool {
        let pad = max(extra, lineWidth / 2 + extra)
        switch tool {
        case .text:
            guard let textBounds else { return false }
            return textBounds.insetBy(dx: -extra, dy: -extra).contains(point)
        case .number:
            return hypot(point.x - start.x, point.y - start.y) <= numberDiameter / 2 + extra
        case .mosaic, .blur:
            return rect.insetBy(dx: -extra, dy: -extra).contains(point)
        case .rect:
            let r = rect
            let outer = r.insetBy(dx: -pad, dy: -pad)
            guard outer.contains(point) else { return false }
            let inner = r.insetBy(dx: pad, dy: pad)
            if inner.width > 0, inner.height > 0, inner.contains(point) { return false }
            return true
        case .ellipse:
            let r = rect
            guard r.insetBy(dx: -pad, dy: -pad).contains(point) else { return false }
            let rx = max(1, r.width / 2)
            let ry = max(1, r.height / 2)
            let nx = (point.x - r.midX) / rx
            let ny = (point.y - r.midY) / ry
            let dist = hypot(nx, ny)
            let band = pad / max(1, min(rx, ry))
            return abs(dist - 1) <= band + 0.08
        case .arrow:
            return Self.distanceToSegment(point, start, end) <= pad + 4
        case .pen, .marker:
            let strokePad = tool == .marker ? max(pad, 6 + extra) : pad
            guard !points.isEmpty else { return false }
            if points.count == 1 {
                return hypot(point.x - points[0].x, point.y - points[0].y) <= strokePad
            }
            for i in 0..<(points.count - 1) {
                if Self.distanceToSegment(point, points[i], points[i + 1]) <= strokePad {
                    return true
                }
            }
            return false
        }
    }

    private static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        if lenSq <= 0.0001 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq))
        let proj = CGPoint(x: a.x + t * abx, y: a.y + t * aby)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

enum AnnotationPalette {
    static let colors: [NSColor] = [
        .systemRed,
        .systemOrange,
        .systemYellow,
        .systemGreen,
        .systemBlue,
        .systemPurple,
        .white,
        .black
    ]

    static let widths: [CGFloat] = [2, 4, 8]
}
