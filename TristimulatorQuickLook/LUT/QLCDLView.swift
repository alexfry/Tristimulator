//
//  QLCDLView.swift
//  TristimulatorQuickLook
//
//  ASC CDL previews.
//    • One correction (.cc, or a .cdl/.ccc holding one): SOP curves, exact
//      Slope / Offset / Power / Saturation values, a saturation indicator
//      and a grey ramp before / after the full CDL.
//    • Several corrections (.ccc, multi-decision .cdl): a scrollable contact
//      sheet of compact cards.
//
//  Curves and swatches use the ASC v1.2 clamped form (OCIO's default CDL
//  style). Swatch colours treat values as display-encoded sRGB.
//

import AppKit

// MARK: - Shared drawing

enum QLCDLDrawing {
    static let names = ["R", "G", "B"]

    static func isNeutralSOP(_ cc: CDLCorrection) -> Bool {
        cc.slope.x == cc.slope.y && cc.slope.y == cc.slope.z
            && cc.offset.x == cc.offset.y && cc.offset.y == cc.offset.z
            && cc.power.x == cc.power.y && cc.power.y == cc.power.z
    }

    static func plot(for cc: CDLCorrection, samples: Int = 256, showAxisLabels: Bool, width: CGFloat) -> QLCurvePlot {
        let neutral = isNeutralSOP(cc)
        let channels = neutral ? [0] : [0, 1, 2]
        let curves = channels.map { c -> QLPlotCurve in
            let pts = (0..<samples).map { i -> CGPoint in
                let x = Double(i) / Double(samples - 1)
                return CGPoint(x: x, y: cc.sop(x, channel: c, style: .asc))
            }
            return QLPlotCurve(color: neutral ? QLLUTStyle.neutral : QLLUTStyle.channel(c), points: pts, width: width)
        }
        return QLCurvePlot(xRange: 0...1, yRange: -0.02...1.02, curves: curves, showAxisLabels: showAxisLabels)
    }

    /// Saturation gauge: track from 0 to max(2, sat), tick at 1, fill from 1 to the value.
    static func drawSaturationBar(in rect: NSRect, saturation: Double) {
        let upper = max(2, ceil(saturation.isFinite ? saturation : 2))
        func x(_ v: Double) -> CGFloat { rect.minX + CGFloat(min(max(v, 0), upper) / upper) * rect.width }
        let track = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        track.fill()
        if saturation.isFinite, abs(saturation - 1) > 1e-9 {
            let a = x(min(1, saturation)), b = x(max(1, saturation))
            let fill = NSRect(x: a, y: rect.minY, width: max(b - a, 1), height: rect.height)
            (saturation > 1 ? QLLUTStyle.boost : QLLUTStyle.cut).setFill()
            NSBezierPath(roundedRect: fill, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        }
        NSColor.labelColor.withAlphaComponent(0.55).setFill()
        NSRect(x: x(1) - 0.5, y: rect.minY - 2, width: 1, height: rect.height + 4).fill()
    }

    /// Two rows of hue swatches: reference (top) and after saturation only (bottom).
    static func drawSaturationSwatches(in rect: NSRect, saturation: Double) {
        let count = 12
        let gap: CGFloat = 2
        let w = (rect.width - gap * CGFloat(count - 1)) / CGFloat(count)
        let h = (rect.height - gap) / 2
        for i in 0..<count {
            let rgb = hsv(Double(i) / Double(count), 0.75, 0.85)
            let x = rect.minX + CGFloat(i) * (w + gap)
            QLLUTStyle.color(rgb).setFill()
            NSRect(x: x, y: rect.minY, width: w, height: h).fill()
            QLLUTStyle.color(CDLMath.saturate(rgb, saturation, style: .asc)).setFill()
            NSRect(x: x, y: rect.minY + h + gap, width: w, height: h).fill()
        }
    }

    /// Grey ramp in (top) and after the full CDL (bottom).
    static func drawRamp(in rect: NSRect, correction cc: CDLCorrection) {
        let steps = max(Int(rect.width / 3), 16)
        let w = rect.width / CGFloat(steps)
        let h = (rect.height - 2) / 2
        for i in 0..<steps {
            let g = Double(i) / Double(steps - 1)
            let x = rect.minX + CGFloat(i) * w
            QLLUTStyle.color(SIMD3(repeating: g)).setFill()
            NSRect(x: x, y: rect.minY, width: w + 0.5, height: h).fill()
            QLLUTStyle.color(cc.apply(SIMD3(repeating: g), style: .asc)).setFill()
            NSRect(x: x, y: rect.minY + h + 2, width: w + 0.5, height: h).fill()
        }
    }

    static func hsv(_ h: Double, _ s: Double, _ v: Double) -> SIMD3<Double> {
        let i = Int(floor(h * 6)) % 6
        let f = h * 6 - floor(h * 6)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0:  return SIMD3(v, t, p)
        case 1:  return SIMD3(q, v, p)
        case 2:  return SIMD3(p, v, t)
        case 3:  return SIMD3(p, q, v)
        case 4:  return SIMD3(t, p, v)
        default: return SIMD3(v, p, q)
        }
    }

    static func descriptionLine(_ cc: CDLCorrection, document: CDLDocument?) -> String? {
        var parts = cc.descriptions
        if let i = cc.inputDescription ?? document?.inputDescription { parts.append("Input: \(i)") }
        if let v = cc.viewingDescription ?? document?.viewingDescription { parts.append("Viewing: \(v)") }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }
}

// MARK: - Single correction

final class QLCDLSingleView: NSView {
    private let correction: CDLCorrection
    private let document: CDLDocument
    private let fileName: String
    private let formatName: String
    private let plot: QLCurvePlot

    init(frame: NSRect, correction: CDLCorrection, document: CDLDocument, fileName: String, formatName: String) {
        self.correction = correction
        self.document = document
        self.fileName = fileName
        self.formatName = formatName
        self.plot = QLCDLDrawing.plot(for: correction, showAxisLabels: true, width: 1.8)
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true    // compact / full layout depends on size
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if QLLUTStyle.isCompact(bounds.size) {
            // Finder's preview pane: id, curves and a saturation bar only.
            let m: CGFloat = 8
            QLText.draw(correction.id ?? fileName, in: NSRect(x: m, y: 6, width: bounds.width - 2 * m, height: 16),
                        font: QLLUTStyle.ui(11, .semibold), color: QLLUTStyle.text)
            var compact = plot
            compact.showAxisLabels = false
            let side = max(min(bounds.width - 2 * m, bounds.height - 28 - 24), 40)
            let x = (bounds.width - side) / 2
            compact.draw(in: NSRect(x: x, y: 28, width: side, height: side), context: ctx)
            QLCDLDrawing.drawSaturationBar(in: NSRect(x: x, y: 28 + side + 10, width: side, height: 5),
                                           saturation: correction.saturation)
            return
        }

        let m: CGFloat = 20
        let title = correction.id ?? fileName
        QLText.draw(title, in: NSRect(x: m, y: 14, width: bounds.width - 2 * m, height: 20),
                    font: QLLUTStyle.ui(15, .semibold), color: QLLUTStyle.text)
        var y: CGFloat = 36
        let sub = correction.id == nil ? formatName : "\(formatName)  ·  \(fileName)"
        QLText.draw(sub, in: NSRect(x: m, y: y, width: bounds.width - 2 * m, height: 15),
                    font: QLLUTStyle.ui(11), color: QLLUTStyle.tertiaryText)
        y += 16
        if let desc = QLCDLDrawing.descriptionLine(correction, document: document) {
            QLText.draw(desc, in: NSRect(x: m, y: y, width: bounds.width - 2 * m, height: 15),
                        font: QLLUTStyle.ui(11), color: QLLUTStyle.secondaryText)
            y += 16
        }
        y += 10

        let available = bounds.height - y - m
        let panelW: CGFloat = 330
        let plotW = max(min(bounds.width - 2 * m - panelW - 20, available + QLCurvePlot.labelGutter.width), 160)
        let plotRect = NSRect(x: m - 4, y: y, width: plotW, height: min(available, plotW))
        plot.draw(in: plotRect, context: ctx)

        let px = plotRect.maxX + 20
        let pw = max(bounds.width - px - m, 200)
        drawValues(at: NSPoint(x: px, y: y), width: pw)
    }

    private func drawValues(at origin: NSPoint, width: CGFloat) {
        let label = QLLUTStyle.ui(11, .medium)
        let mono = QLLUTStyle.mono(12)
        let colW: CGFloat = min((width - 80) / 3, 86)
        let right0 = origin.x + 80 + colW
        var y = origin.y

        for c in 0..<3 {
            QLText.drawRight(QLCDLDrawing.names[c], rightX: right0 + CGFloat(c) * colW, y: y,
                             font: QLLUTStyle.mono(11, .semibold), color: QLLUTStyle.channel(c))
        }
        y += 20
        let rows: [(String, SIMD3<Double>)] = [("Slope", correction.slope), ("Offset", correction.offset), ("Power", correction.power)]
        for (name, v) in rows {
            QLText.draw(name, at: NSPoint(x: origin.x, y: y + 1), font: label, color: QLLUTStyle.secondaryText)
            for c in 0..<3 {
                QLText.drawRight(QLLUTStyle.number(v[c], digits: 4), rightX: right0 + CGFloat(c) * colW, y: y,
                                 font: mono, color: QLLUTStyle.text)
            }
            y += 20
        }
        y += 4
        QLText.draw("Saturation", at: NSPoint(x: origin.x, y: y + 1), font: label, color: QLLUTStyle.secondaryText)
        QLText.drawRight(QLLUTStyle.number(correction.saturation, digits: 4), rightX: right0, y: y,
                         font: mono, color: QLLUTStyle.text)
        y += 24

        let barW = min(width, 3 * colW + 80)
        QLCDLDrawing.drawSaturationBar(in: NSRect(x: origin.x, y: y, width: barW, height: 6),
                                       saturation: correction.saturation)
        y += 12
        let scaleFont = QLLUTStyle.mono(9)
        let upper = max(2, ceil(correction.saturation.isFinite ? correction.saturation : 2))
        QLText.draw("0", at: NSPoint(x: origin.x, y: y), font: scaleFont, color: QLLUTStyle.tertiaryText)
        let oneX = origin.x + barW * CGFloat(1 / upper)
        QLText.draw("1", at: NSPoint(x: oneX - 3, y: y), font: scaleFont, color: QLLUTStyle.tertiaryText)
        QLText.drawRight(QLLUTStyle.axisLabel(upper), rightX: origin.x + barW, y: y, font: scaleFont, color: QLLUTStyle.tertiaryText)
        y += 22

        QLText.draw("Saturation only  (top 1.0, bottom ×\(QLLUTStyle.number(correction.saturation, digits: 2)))",
                    in: NSRect(x: origin.x, y: y, width: barW, height: 14), font: QLLUTStyle.ui(10), color: QLLUTStyle.tertiaryText)
        y += 16
        QLCDLDrawing.drawSaturationSwatches(in: NSRect(x: origin.x, y: y, width: barW, height: 34),
                                            saturation: correction.saturation)
        y += 46

        QLText.draw("Grey ramp  (top in, bottom full CDL)",
                    in: NSRect(x: origin.x, y: y, width: barW, height: 14), font: QLLUTStyle.ui(10), color: QLLUTStyle.tertiaryText)
        y += 16
        QLCDLDrawing.drawRamp(in: NSRect(x: origin.x, y: y, width: barW, height: 34), correction: correction)
        y += 44

        QLText.draw("ASC CDL v1.2 (clamped)  ·  Rec.709 luma for saturation",
                    in: NSRect(x: origin.x, y: y, width: barW, height: 14), font: QLLUTStyle.ui(9.5), color: QLLUTStyle.tertiaryText)
    }
}

// MARK: - Contact sheet

final class QLCDLContactSheetView: NSView {
    private let scrollView: NSScrollView
    private let sheet: QLCDLSheetDocumentView

    init(frame: NSRect, document: CDLDocument, fileName: String, formatName: String) {
        scrollView = NSScrollView(frame: NSRect(origin: .zero, size: frame.size))
        sheet = QLCDLSheetDocumentView(document: document, fileName: fileName, formatName: formatName)
        super.init(frame: frame)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = sheet
        addSubview(scrollView)
        relayout()
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    private func relayout() {
        scrollView.frame = bounds
        let w = max(scrollView.contentSize.width, 1)
        sheet.frame = NSRect(x: 0, y: 0, width: w, height: max(sheet.height(forWidth: w), scrollView.contentSize.height))
        sheet.needsDisplay = true
    }
}

final class QLCDLSheetDocumentView: NSView {
    private let document: CDLDocument
    private let fileName: String
    private let formatName: String
    private let plots: [QLCurvePlot]

    private let margin: CGFloat = 20
    private let gap: CGFloat = 14
    private let minCardWidth: CGFloat = 240
    private let cardHeight: CGFloat = 212
    private let headerHeight: CGFloat = 70

    init(document: CDLDocument, fileName: String, formatName: String) {
        self.document = document
        self.fileName = fileName
        self.formatName = formatName
        self.plots = document.corrections.map { QLCDLDrawing.plot(for: $0, samples: 96, showAxisLabels: false, width: 1.3) }
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true    // compact / full layout depends on size
    }

    private func columns(forWidth w: CGFloat) -> Int {
        max(1, Int((w - 2 * margin + gap) / (minCardWidth + gap)))
    }

    func height(forWidth w: CGFloat) -> CGFloat {
        let cols = columns(forWidth: w)
        let rows = (document.corrections.count + cols - 1) / cols
        return headerHeight + CGFloat(rows) * (cardHeight + gap) - gap + margin
    }

    private func cardRect(_ i: Int) -> NSRect {
        let cols = columns(forWidth: bounds.width)
        let cardW = (bounds.width - 2 * margin - CGFloat(cols - 1) * gap) / CGFloat(cols)
        let row = i / cols, col = i % cols
        return NSRect(x: margin + CGFloat(col) * (cardW + gap),
                      y: headerHeight + CGFloat(row) * (cardHeight + gap),
                      width: cardW, height: cardHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let count = document.corrections.count
        QLText.draw(fileName, in: NSRect(x: margin, y: 14, width: bounds.width - 2 * margin, height: 20),
                    font: QLLUTStyle.ui(15, .semibold), color: QLLUTStyle.text)
        var meta = ["\(formatName)", "\(count) corrections"]
        if let i = document.inputDescription { meta.append("Input: \(i)") }
        if let v = document.viewingDescription { meta.append("Viewing: \(v)") }
        meta.append(contentsOf: document.descriptions)
        QLText.draw(meta.joined(separator: "  ·  "), in: NSRect(x: margin, y: 38, width: bounds.width - 2 * margin, height: 15),
                    font: QLLUTStyle.ui(11), color: QLLUTStyle.secondaryText)

        for i in 0..<count {
            let r = cardRect(i)
            guard r.intersects(dirtyRect) else { continue }
            drawCard(i, in: r, context: ctx)
        }
    }

    private func drawCard(_ i: Int, in r: NSRect, context ctx: CGContext) {
        let cc = document.corrections[i]
        QLLUTStyle.roundedPanel(r)
        let inner = r.insetBy(dx: 10, dy: 0)
        let indexText = "#\(i + 1)"
        let indexW = QLText.size(indexText, QLLUTStyle.mono(10)).width
        QLText.draw(cc.id ?? "(no id)", in: NSRect(x: inner.minX, y: r.minY + 8, width: inner.width - indexW - 8, height: 16),
                    font: QLLUTStyle.ui(12, .semibold), color: cc.id == nil ? QLLUTStyle.tertiaryText : QLLUTStyle.text)
        QLText.draw(indexText, at: NSPoint(x: inner.maxX - indexW, y: r.minY + 9), font: QLLUTStyle.mono(10), color: QLLUTStyle.tertiaryText)
        if let d = cc.descriptions.first {
            QLText.draw(d, in: NSRect(x: inner.minX, y: r.minY + 25, width: inner.width, height: 13),
                        font: QLLUTStyle.ui(10), color: QLLUTStyle.tertiaryText)
        }

        plots[i].draw(in: NSRect(x: inner.minX, y: r.minY + 42, width: inner.width, height: 84), context: ctx)

        let mono = QLLUTStyle.mono(10)
        var y = r.minY + 134
        QLText.draw("Sat", at: NSPoint(x: inner.minX, y: y - 1), font: QLLUTStyle.ui(10, .medium), color: QLLUTStyle.secondaryText)
        let satText = QLLUTStyle.number(cc.saturation, digits: 4)
        let satW = QLText.size(satText, mono).width
        QLCDLDrawing.drawSaturationBar(in: NSRect(x: inner.minX + 30, y: y + 4, width: inner.width - 40 - satW, height: 5),
                                       saturation: cc.saturation)
        QLText.drawRight(satText, rightX: inner.maxX, y: y - 1, font: mono, color: QLLUTStyle.text)
        y += 18

        let colW = (inner.width - 18) / 3
        let rows: [(String, SIMD3<Double>)] = [("S", cc.slope), ("O", cc.offset), ("P", cc.power)]
        for (name, v) in rows {
            QLText.draw(name, at: NSPoint(x: inner.minX, y: y), font: QLLUTStyle.mono(10, .semibold), color: QLLUTStyle.secondaryText)
            for c in 0..<3 {
                QLText.drawRight(QLLUTStyle.number(v[c], digits: 4), rightX: inner.minX + 18 + CGFloat(c + 1) * colW, y: y,
                                 font: mono, color: QLLUTStyle.text)
            }
            y += 15
        }
    }
}
