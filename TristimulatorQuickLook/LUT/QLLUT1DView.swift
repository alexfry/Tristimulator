//
//  QLLUT1DView.swift
//  TristimulatorQuickLook
//
//  1D LUT preview (.cube LUT_1D_SIZE, .spi1d): R, G, B curves (or one neutral
//  curve) over the LUT's input domain, with a dashed identity diagonal.
//

import AppKit

final class QLLUT1DView: NSView {
    private let table: LUT1DTable
    private let title: String
    private let fileName: String
    private let formatName: String
    private let plot: QLCurvePlot

    init(frame: NSRect, table: LUT1DTable, title: String, fileName: String, formatName: String) {
        self.table = table
        self.title = title
        self.fileName = fileName
        self.formatName = formatName
        self.plot = QLLUTCurves.plot(for: table)
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true    // compact / full layout depends on size
    }

    private var metaLine: String {
        var parts = [formatName, "\(table.count) samples"]
        parts.append(table.components == 1 ? "1 component" : "\(table.components) components")
        let neutralDomain = table.domainMin.x == table.domainMin.y && table.domainMin.y == table.domainMin.z
            && table.domainMax.x == table.domainMax.y && table.domainMax.y == table.domainMax.z
        if neutralDomain {
            parts.append("in " + QLLUTStyle.range(Double(table.domainMin.x), Double(table.domainMax.x)))
        } else {
            let names = ["R", "G", "B"]
            parts.append("in " + (0..<3).map {
                "\(names[$0]) " + QLLUTStyle.range(Double(table.domainMin[$0]), Double(table.domainMax[$0]))
            }.joined(separator: " "))
        }
        let out = table.outputRange
        parts.append("out " + QLLUTStyle.range(Double(out.lowerBound), Double(out.upperBound)))
        return parts.joined(separator: "  ·  ")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if QLLUTStyle.isCompact(bounds.size) {
            // Finder's preview pane: title and curves only.
            let m: CGFloat = 8
            QLText.draw(title, in: NSRect(x: m, y: 6, width: bounds.width - 2 * m, height: 16),
                        font: QLLUTStyle.ui(11, .semibold), color: QLLUTStyle.text)
            var compact = plot
            compact.showAxisLabels = false
            let side = max(min(bounds.width - 2 * m, bounds.height - 28 - m), 40)
            compact.draw(in: NSRect(x: (bounds.width - side) / 2, y: 28, width: side, height: side), context: ctx)
            return
        }

        let m: CGFloat = 20
        var legendWidth: CGFloat = 0
        if !table.isNeutral {
            // R G B legend, right-aligned in the header.
            var x = bounds.width - m
            for c in (0..<3).reversed() {
                let s = ["R", "G", "B"][c]
                let w = QLText.size(s, QLLUTStyle.mono(11, .semibold)).width
                x -= w
                QLText.draw(s, at: NSPoint(x: x, y: 16), font: QLLUTStyle.mono(11, .semibold), color: QLLUTStyle.channel(c))
                x -= 8
            }
            legendWidth = bounds.width - m - x
        }
        QLText.draw(title, in: NSRect(x: m, y: 14, width: bounds.width - 2 * m - legendWidth - 8, height: 20),
                    font: QLLUTStyle.ui(15, .semibold), color: QLLUTStyle.text)
        var y: CGFloat = 36
        if title != fileName {
            QLText.draw(fileName, in: NSRect(x: m, y: y, width: bounds.width - 2 * m, height: 15),
                        font: QLLUTStyle.ui(11), color: QLLUTStyle.tertiaryText)
            y += 16
        }
        QLText.draw(metaLine, in: NSRect(x: m, y: y, width: bounds.width - 2 * m, height: 15),
                    font: QLLUTStyle.mono(10.5), color: QLLUTStyle.secondaryText)
        y += 26

        let plotRect = NSRect(x: m - 4, y: y, width: bounds.width - 2 * m + 4, height: bounds.height - y - m + 4)
        plot.draw(in: plotRect, context: ctx)
    }
}
