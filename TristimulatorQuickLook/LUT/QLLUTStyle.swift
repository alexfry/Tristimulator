//
//  QLLUTStyle.swift
//  TristimulatorQuickLook
//
//  Shared colours, fonts, number formatting and text drawing for the LUT
//  previews. All LUT preview views are flipped (y grows downward).
//

import AppKit

enum QLLUTStyle {
    static let background    = NSColor(srgbRed: 0.075, green: 0.078, blue: 0.086, alpha: 1)
    static let panel         = NSColor(srgbRed: 0.115, green: 0.120, blue: 0.132, alpha: 1)
    static let plotBackground = NSColor(srgbRed: 0.095, green: 0.099, blue: 0.108, alpha: 1)
    static let panelStroke   = NSColor(white: 1, alpha: 0.08)
    static let grid          = NSColor(white: 1, alpha: 0.06)
    static let gridMajor     = NSColor(white: 1, alpha: 0.16)
    static let identity      = NSColor(white: 1, alpha: 0.32)
    static let text          = NSColor(white: 0.93, alpha: 1)
    static let secondaryText = NSColor(white: 0.64, alpha: 1)
    static let tertiaryText  = NSColor(white: 0.44, alpha: 1)
    static let overlayFill   = NSColor(white: 0, alpha: 0.45)

    static let red     = NSColor(srgbRed: 1.00, green: 0.36, blue: 0.34, alpha: 1)
    static let green   = NSColor(srgbRed: 0.38, green: 0.88, blue: 0.42, alpha: 1)
    static let blue    = NSColor(srgbRed: 0.38, green: 0.58, blue: 1.00, alpha: 1)
    static let neutral = NSColor(white: 0.92, alpha: 1)
    static let boost   = NSColor(srgbRed: 1.00, green: 0.66, blue: 0.28, alpha: 1)
    static let cut     = NSColor(srgbRed: 0.45, green: 0.68, blue: 1.00, alpha: 1)

    static func channel(_ c: Int) -> NSColor {
        switch c {
        case 0:  return red
        case 1:  return green
        default: return blue
        }
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func ui(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    /// Display colour for an RGB triple treated as display-encoded sRGB, clamped to [0, 1].
    static func color(_ rgb: SIMD3<Double>, alpha: CGFloat = 1) -> NSColor {
        func c(_ v: Double) -> CGFloat { v.isFinite ? CGFloat(min(max(v, 0), 1)) : 0 }
        return NSColor(srgbRed: c(rgb.x), green: c(rgb.y), blue: c(rgb.z), alpha: alpha)
    }

    /// Fixed-point with "digits" decimals; switches to %g for very large or tiny magnitudes.
    static func number(_ v: Double, digits: Int = 4) -> String {
        guard v.isFinite else { return v.isNaN ? "nan" : (v > 0 ? "inf" : "-inf") }
        let a = abs(v)
        if a != 0, a >= 100_000 || a < 0.5 * pow(10, -Double(digits)) {
            return String(format: "%.\(max(digits - 1, 1))e", v)
        }
        var s = String(format: "%.\(digits)f", v)
        if s.hasPrefix("-"), (Double(s) ?? 1) == 0 { s.removeFirst() }
        return s
    }

    static func number(_ v: Float, digits: Int = 4) -> String { number(Double(v), digits: digits) }

    /// "[a, b]" for a range.
    static func range(_ lo: Double, _ hi: Double, digits: Int = 4) -> String {
        "[\(number(lo, digits: digits)), \(number(hi, digits: digits))]"
    }

    /// Compact axis label: trims trailing zeros.
    static func axisLabel(_ v: Double) -> String {
        guard v.isFinite else { return "" }
        var s = String(format: abs(v) >= 1000 ? "%.0f" : "%.3f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "-0" { s = "0" }
        return s
    }

    static func roundedPanel(_ rect: NSRect, radius: CGFloat = 8, fill: NSColor = panel, stroke: NSColor? = panelStroke) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// Text drawing for flipped views.
enum QLText {
    static func attributes(_ font: NSFont, _ color: NSColor,
                           align: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineBreakMode = .byTruncatingTail
        return [.font: font, .foregroundColor: color, .paragraphStyle: para]
    }

    static func size(_ s: String, _ font: NSFont) -> NSSize {
        (s as NSString).size(withAttributes: [.font: font])
    }

    /// Single line with its top-left at "point".
    @discardableResult
    static func draw(_ s: String, at point: NSPoint, font: NSFont, color: NSColor) -> NSSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        (s as NSString).draw(at: point, withAttributes: attrs)
        return (s as NSString).size(withAttributes: attrs)
    }

    /// Single line truncated with an ellipsis to fit "rect".
    static func draw(_ s: String, in rect: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left) {
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: attributes(font, color, align: align))
    }

    /// Single line whose right edge sits at "rightX".
    static func drawRight(_ s: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
        let w = size(s, font).width
        draw(s, at: NSPoint(x: rightX - w, y: y), font: font, color: color)
    }
}

/// Centred title and message, used when a file can't be parsed.
final class QLLUTMessageView: NSView {
    private let title: String
    private let message: String
    private let detail: String?

    init(frame: NSRect, title: String, message: String, detail: String? = nil) {
        self.title = title
        self.message = message
        self.detail = detail
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        QLLUTStyle.background.setFill()
        bounds.fill()
        let w = min(bounds.width - 40, 560)
        let x = (bounds.width - w) / 2
        let y = max(bounds.height / 2 - 48, 16)
        QLText.draw(title, in: NSRect(x: x, y: y, width: w, height: 22),
                    font: QLLUTStyle.ui(15, .semibold), color: QLLUTStyle.text, align: .center)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        (message as NSString).draw(with: NSRect(x: x, y: y + 30, width: w, height: 60),
                                   options: [.usesLineFragmentOrigin],
                                   attributes: [.font: QLLUTStyle.mono(11), .foregroundColor: QLLUTStyle.secondaryText,
                                                .paragraphStyle: para])
        if let detail {
            QLText.draw(detail, in: NSRect(x: x, y: y + 96, width: w, height: 16),
                        font: QLLUTStyle.ui(11), color: QLLUTStyle.tertiaryText, align: .center)
        }
    }
}
