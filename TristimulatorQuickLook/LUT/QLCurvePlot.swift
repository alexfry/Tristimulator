//
//  QLCurvePlot.swift
//  TristimulatorQuickLook
//
//  Core Graphics 2D curve plot used by the 1D LUT view, the CDL views and
//  the 3D view's shaper inset. Draws into a rect of a flipped view.
//

import AppKit

struct QLPlotCurve {
    var color: NSColor
    /// Points in data space (x = input, y = output). Non-finite points break the line.
    var points: [CGPoint]
    var width: CGFloat = 1.6
}

struct QLCurvePlot {
    var xRange: ClosedRange<Double>
    var yRange: ClosedRange<Double>
    var curves: [QLPlotCurve]
    var showIdentity = true
    var showAxisLabels = true
    var gridDivisions = 4
    var background: NSColor? = QLLUTStyle.plotBackground

    /// Width reserved left of / below the plot area for axis labels.
    static let labelGutter = NSSize(width: 46, height: 18)

    func draw(in rect: NSRect, context ctx: CGContext) {
        var plot = rect
        if showAxisLabels {
            plot = NSRect(x: rect.minX + Self.labelGutter.width, y: rect.minY + 4,
                          width: rect.width - Self.labelGutter.width - 6,
                          height: rect.height - Self.labelGutter.height - 4)
        }
        guard plot.width > 8, plot.height > 8 else { return }

        let x0 = xRange.lowerBound, x1 = xRange.upperBound
        let y0 = yRange.lowerBound, y1 = yRange.upperBound
        let dx = max(x1 - x0, 1e-12), dy = max(y1 - y0, 1e-12)
        func px(_ x: Double) -> CGFloat { plot.minX + CGFloat((x - x0) / dx) * plot.width }
        func py(_ y: Double) -> CGFloat {
            let v = plot.maxY - CGFloat((y - y0) / dy) * plot.height
            return min(max(v, -1e6), 1e6)
        }

        ctx.saveGState()
        if let background {
            ctx.setFillColor(background.cgColor)
            ctx.fill(plot)
        }

        // Grid
        ctx.setLineWidth(1)
        ctx.setStrokeColor(QLLUTStyle.grid.cgColor)
        let divs = max(gridDivisions, 1)
        for i in 1..<divs {
            let fx = plot.minX + plot.width * CGFloat(i) / CGFloat(divs)
            let fy = plot.minY + plot.height * CGFloat(i) / CGFloat(divs)
            ctx.move(to: CGPoint(x: fx, y: plot.minY)); ctx.addLine(to: CGPoint(x: fx, y: plot.maxY))
            ctx.move(to: CGPoint(x: plot.minX, y: fy)); ctx.addLine(to: CGPoint(x: plot.maxX, y: fy))
        }
        ctx.strokePath()

        // 0 and 1 reference lines when they fall inside the range (useful for log / HDR domains).
        ctx.setStrokeColor(QLLUTStyle.gridMajor.withAlphaComponent(0.10).cgColor)
        for v in [0.0, 1.0] {
            if v > x0 && v < x1 { ctx.move(to: CGPoint(x: px(v), y: plot.minY)); ctx.addLine(to: CGPoint(x: px(v), y: plot.maxY)) }
            if v > y0 && v < y1 { ctx.move(to: CGPoint(x: plot.minX, y: py(v))); ctx.addLine(to: CGPoint(x: plot.maxX, y: py(v))) }
        }
        ctx.strokePath()

        ctx.setStrokeColor(QLLUTStyle.gridMajor.cgColor)
        ctx.stroke(plot.insetBy(dx: 0.5, dy: 0.5))

        ctx.clip(to: plot)

        // Identity diagonal, where y = x is inside both ranges.
        if showIdentity {
            let lo = max(x0, y0), hi = min(x1, y1)
            if hi > lo {
                ctx.saveGState()
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.setStrokeColor(QLLUTStyle.identity.cgColor)
                ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: px(lo), y: py(lo)))
                ctx.addLine(to: CGPoint(x: px(hi), y: py(hi)))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // Curves. On dark backgrounds additive blending turns overlapping R, G, B white.
        if curves.count > 1, QLLUTStyle.drawingIsDark { ctx.setBlendMode(.plusLighter) }
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        for curve in curves {
            let path = CGMutablePath()
            var penDown = false
            for p in curve.points {
                guard p.x.isFinite, p.y.isFinite else { penDown = false; continue }
                let q = CGPoint(x: px(Double(p.x)), y: py(Double(p.y)))
                if penDown { path.addLine(to: q) } else { path.move(to: q); penDown = true }
            }
            ctx.addPath(path)
            ctx.setStrokeColor(curve.color.cgColor)
            ctx.setLineWidth(curve.width)
            ctx.strokePath()
        }
        ctx.restoreGState()

        guard showAxisLabels else { return }
        let font = QLLUTStyle.mono(9)
        let color = QLLUTStyle.tertiaryText
        for (i, v) in [x0, (x0 + x1) / 2, x1].enumerated() {
            let s = QLLUTStyle.axisLabel(v)
            let w = QLText.size(s, font).width
            var x = px(v) - w / 2
            if i == 0 { x = plot.minX }
            if i == 2 { x = plot.maxX - w }
            QLText.draw(s, at: NSPoint(x: x, y: plot.maxY + 4), font: font, color: color)
        }
        for (i, v) in [y0, (y0 + y1) / 2, y1].enumerated() {
            let s = QLLUTStyle.axisLabel(v)
            let h = QLText.size(s, font).height
            var y = py(v) - h / 2
            if i == 0 { y = plot.maxY - h }
            if i == 2 { y = plot.minY }
            QLText.drawRight(s, rightX: plot.minX - 6, y: y, font: font, color: color)
        }
    }

    /// lo…hi widened to include "include" and padded by "pad" of the span on both sides.
    static func paddedRange(_ lo: Double, _ hi: Double, include: ClosedRange<Double>? = nil,
                            pad: Double = 0.04) -> ClosedRange<Double> {
        var a = lo.isFinite ? lo : 0
        var b = hi.isFinite ? hi : 1
        if let include {
            a = min(a, include.lowerBound)
            b = max(b, include.upperBound)
        }
        if b - a < 1e-9 { a -= 0.5; b += 0.5 }
        let p = (b - a) * pad
        return (a - p)...(b + p)
    }

    /// Evenly spread sample indices, at most "maxPoints", always including the last one.
    static func sampleIndices(count: Int, maxPoints: Int) -> [Int] {
        guard count > 0 else { return [] }
        guard count > maxPoints, maxPoints > 1 else { return Array(0..<count) }
        let step = Double(count - 1) / Double(maxPoints - 1)
        var out: [Int] = []
        out.reserveCapacity(maxPoints)
        for i in 0..<maxPoints {
            let v = Int((Double(i) * step).rounded())
            if out.last != v { out.append(v) }
        }
        if out.last != count - 1 { out.append(count - 1) }
        return out
    }
}

enum QLLUTCurves {
    /// One neutral curve when the channels match, otherwise R, G and B.
    static func curves(for table: LUT1DTable, maxPoints: Int = 2048, width: CGFloat = 1.6) -> [QLPlotCurve] {
        let idx = QLCurvePlot.sampleIndices(count: table.count, maxPoints: maxPoints)
        let channels = table.isNeutral ? [0] : [0, 1, 2]
        return channels.map { c in
            let pts = idx.map { i in
                CGPoint(x: CGFloat(table.inputValue(at: i, channel: c)), y: CGFloat(table.values[i][c]))
            }
            return QLPlotCurve(color: table.isNeutral ? QLLUTStyle.neutral : QLLUTStyle.channel(c),
                               points: pts, width: width)
        }
    }

    /// A plot framed on the table's domain and output range (always showing 0…1 for context).
    static func plot(for table: LUT1DTable, showAxisLabels: Bool = true, maxPoints: Int = 2048,
                     width: CGFloat = 1.6) -> QLCurvePlot {
        let inR = table.inputRange
        let outR = table.outputRange
        let x = Double(inR.lowerBound)...Double(inR.upperBound)
        let y = QLCurvePlot.paddedRange(Double(outR.lowerBound), Double(outR.upperBound), include: 0...1)
        return QLCurvePlot(xRange: x, yRange: y,
                           curves: curves(for: table, maxPoints: maxPoints, width: width),
                           showAxisLabels: showAxisLabels)
    }
}
