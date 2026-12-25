//
//  QLSpiMtxView.swift
//  TristimulatorQuickLook
//
//  .spimtx preview: the 3×3 matrix and offset in aligned monospace, with
//  determinant, row sums, identity check and basis swatches (pure R, G, B and
//  white through the matrix). The offset is shown applied (file value / 65535,
//  as OpenColorIO reads it) with the raw file values beneath.
//

import AppKit

final class QLSpiMtxView: NSView {
    private let matrix: SpiMatrix
    private let fileName: String

    init(frame: NSRect, matrix: SpiMatrix, fileName: String) {
        self.matrix = matrix
        self.fileName = fileName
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
        if QLLUTStyle.isCompact(bounds.size) {
            drawCompact()
            return
        }

        let cardW = min(bounds.width - 40, 640)
        let cardH = min(bounds.height - 40, 372)
        let card = NSRect(x: (bounds.width - cardW) / 2, y: max((bounds.height - cardH) / 2, 20), width: cardW, height: cardH)
        QLLUTStyle.roundedPanel(card, radius: 10)

        let x0 = card.minX + 22
        var y = card.minY + 18
        QLText.draw(fileName, in: NSRect(x: x0, y: y, width: cardW - 44, height: 20),
                    font: QLLUTStyle.ui(15, .semibold), color: QLLUTStyle.text)
        y += 22
        QLText.draw("SPI matrix  ·  out = M · in + offset  ·  offset = file value ÷ 65535",
                    in: NSRect(x: x0, y: y, width: cardW - 44, height: 15), font: QLLUTStyle.ui(11), color: QLLUTStyle.tertiaryText)
        y += 30

        // Matrix grid.
        let mono = QLLUTStyle.mono(13)
        let small = QLLUTStyle.mono(10.5, .semibold)
        let labelW: CGFloat = 44
        let colW = min((cardW - 44 - labelW - 24) / 4, 118)
        func colRight(_ c: Int) -> CGFloat { x0 + labelW + CGFloat(c + 1) * colW + (c == 3 ? 24 : 0) }
        let heads = ["R in", "G in", "B in", "offset"]
        for c in 0..<4 {
            QLText.drawRight(heads[c], rightX: colRight(c), y: y, font: small,
                             color: c < 3 ? QLLUTStyle.channel(c) : QLLUTStyle.secondaryText)
        }
        y += 20
        let gridTop = y
        for r in 0..<3 {
            QLText.draw(["R out", "G out", "B out"][r], at: NSPoint(x: x0, y: y + 1), font: small, color: QLLUTStyle.channel(r))
            for c in 0..<3 {
                let v = matrix.rows[r][c]
                if r == c {
                    NSColor.labelColor.withAlphaComponent(0.05).setFill()
                    NSBezierPath(roundedRect: NSRect(x: colRight(c) - colW + 10, y: y - 2, width: colW - 6, height: 20),
                                 xRadius: 4, yRadius: 4).fill()
                }
                QLText.drawRight(QLLUTStyle.number(v, digits: 6), rightX: colRight(c), y: y, font: mono, color: QLLUTStyle.text)
            }
            QLText.drawRight(QLLUTStyle.number(matrix.offset[r], digits: 6), rightX: colRight(3), y: y, font: mono,
                             color: matrix.isOffsetZero() ? QLLUTStyle.tertiaryText : QLLUTStyle.text)
            y += 24
        }
        // Divider between the 3×3 and the offset column.
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSRect(x: colRight(2) + 12, y: gridTop - 4, width: 1, height: 3 * 24).fill()
        QLText.drawRight("raw " + (0..<3).map { QLLUTStyle.axisLabel(matrix.rawOffset[$0]) }.joined(separator: " "),
                         rightX: colRight(3), y: y, font: QLLUTStyle.mono(9.5), color: QLLUTStyle.tertiaryText)
        y += 26

        // Indicators.
        var chipX = x0
        func chip(_ text: String, _ color: NSColor) {
            let f = QLLUTStyle.mono(10.5)
            let w = QLText.size(text, f).width + 16
            let r = NSRect(x: chipX, y: y, width: w, height: 20)
            QLLUTStyle.roundedPanel(r, radius: 10, fill: NSColor.labelColor.withAlphaComponent(0.05), stroke: NSColor.labelColor.withAlphaComponent(0.10))
            QLText.draw(text, at: NSPoint(x: r.minX + 8, y: r.minY + 3), font: f, color: color)
            chipX += w + 8
        }
        chip("det " + QLLUTStyle.number(matrix.determinant, digits: 5), QLLUTStyle.text)
        let s = matrix.rowSums
        chip("row sums " + [s.x, s.y, s.z].map { QLLUTStyle.number($0, digits: 4) }.joined(separator: " "),
             matrix.preservesWhite ? QLLUTStyle.green : QLLUTStyle.text)
        if matrix.isIdentity() {
            chip("identity", QLLUTStyle.green)
        } else if matrix.preservesWhite && matrix.isOffsetZero() {
            chip("white-preserving", QLLUTStyle.green)
        }
        y += 34

        // Basis swatches.
        let basis: [(String, SIMD3<Double>)] = [("R", SIMD3(1, 0, 0)), ("G", SIMD3(0, 1, 0)), ("B", SIMD3(0, 0, 1)), ("W", SIMD3(1, 1, 1))]
        let swW = min((cardW - 44 - 3 * 12) / 4, 130)
        for (i, item) in basis.enumerated() {
            let sx = x0 + CGFloat(i) * (swW + 12)
            let out = matrix.apply(item.1)
            let half = swW / 2
            QLLUTStyle.color(item.1).setFill()
            NSRect(x: sx, y: y, width: half, height: 30).fill()
            QLLUTStyle.color(out).setFill()
            NSRect(x: sx + half, y: y, width: half, height: 30).fill()
            NSColor.labelColor.withAlphaComponent(0.12).setStroke()
            NSBezierPath(rect: NSRect(x: sx + 0.5, y: y + 0.5, width: swW - 1, height: 29)).stroke()
            QLText.draw("\(item.0) →", at: NSPoint(x: sx, y: y + 34), font: QLLUTStyle.mono(10, .semibold), color: QLLUTStyle.secondaryText)
            QLText.draw([out.x, out.y, out.z].map { QLLUTStyle.number($0, digits: 3) }.joined(separator: " "),
                        in: NSRect(x: sx, y: y + 48, width: swW, height: 13), font: QLLUTStyle.mono(9.5), color: QLLUTStyle.tertiaryText)
        }
    }

    /// Finder's preview pane: the matrix and offset only.
    private func drawCompact() {
        let m: CGFloat = 8
        QLText.draw(fileName, in: NSRect(x: m, y: 6, width: bounds.width - 2 * m, height: 16),
                    font: QLLUTStyle.ui(11, .semibold), color: QLLUTStyle.text)
        let font = QLLUTStyle.mono(9.5)
        let colW = (bounds.width - 2 * m) / 4
        var y: CGFloat = 30
        for r in 0..<3 {
            for c in 0..<4 {
                let v = c < 3 ? matrix.rows[r][c] : matrix.offset[r]
                QLText.drawRight(QLLUTStyle.number(v, digits: 4), rightX: m + CGFloat(c + 1) * colW, y: y, font: font,
                                 color: c < 3 ? QLLUTStyle.text : QLLUTStyle.secondaryText)
            }
            y += 15
        }
    }
}
