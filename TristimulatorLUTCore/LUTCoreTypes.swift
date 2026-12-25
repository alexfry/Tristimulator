//
//  LUTCoreTypes.swift
//  TristimulatorLUTCore
//
//  Shared, Foundation-only model types for the Quick Look LUT previews.
//  This folder is compiled into both TristimulatorQuickLook (the previews)
//  and TristimulatorTests (the parser tests), so it must not import AppKit,
//  Metal or anything from the main app.
//

import Foundation

/// The LUT / grade file types the Quick Look extension previews.
enum LUTFileFormat: String, CaseIterable {
    case cube
    case spi1d
    case spi3d
    case cdl
    case cc
    case ccc
    case spimtx

    /// Case-insensitive match on a file extension ("CUBE", "Cube" and "cube" all match).
    init?(pathExtension: String) {
        self.init(rawValue: pathExtension.lowercased())
    }

    init?(url: URL) {
        self.init(pathExtension: url.pathExtension)
    }

    var displayName: String {
        switch self {
        case .cube:   return "Cube LUT"
        case .spi1d:  return "SPI 1D LUT"
        case .spi3d:  return "SPI 3D LUT"
        case .cdl:    return "ASC CDL"
        case .cc:     return "ASC Color Correction"
        case .ccc:    return "ASC Color Correction Collection"
        case .spimtx: return "SPI Matrix"
        }
    }

    /// True for the XML-based ASC CDL family.
    var isCDLFamily: Bool { self == .cdl || self == .cc || self == .ccc }
}

/// A parse failure with an optional 1-based line number.
struct LUTParseError: Error, Equatable, CustomStringConvertible {
    let message: String
    let line: Int?

    init(_ message: String, line: Int? = nil) {
        self.message = message
        self.line = line
    }

    var description: String {
        if let line { return "Line \(line): \(message)" }
        return message
    }
}

extension LUTParseError: LocalizedError {
    var errorDescription: String? { description }
}

// MARK: - 1D table

/// A sampled 1D LUT. Every entry holds R, G and B; single-component sources
/// (spi1d "Components 1") are replicated into all three channels.
struct LUT1DTable: Equatable {
    /// Input value of the first sample, per channel.
    var domainMin: SIMD3<Float>
    /// Input value of the last sample, per channel.
    var domainMax: SIMD3<Float>
    /// Components stored in the source file (1, 2 or 3).
    var components: Int
    /// Output samples, evenly spaced across the domain.
    var values: [SIMD3<Float>]

    var count: Int { values.count }

    /// Input value of sample "index" for "channel" (0 = R, 1 = G, 2 = B).
    func inputValue(at index: Int, channel: Int) -> Float {
        let t = Float(index) / Float(max(count - 1, 1))
        return domainMin[channel] + t * (domainMax[channel] - domainMin[channel])
    }

    /// True when the three channels are identical, so one neutral curve tells the whole story.
    var isNeutral: Bool {
        if components == 1 { return true }
        if domainMin.x != domainMin.y || domainMin.y != domainMin.z { return false }
        if domainMax.x != domainMax.y || domainMax.y != domainMax.z { return false }
        return values.allSatisfy { $0.x == $0.y && $0.y == $0.z }
    }

    /// Smallest and largest finite output value across all channels (0...1 when there are none).
    var outputRange: ClosedRange<Float> {
        LUTMath.finiteRange(values.lazy.flatMap { [$0.x, $0.y, $0.z] })
    }

    /// Smallest domain start and largest domain end across the channels.
    var inputRange: ClosedRange<Float> {
        let lo = min(domainMin.x, domainMin.y, domainMin.z)
        let hi = max(domainMax.x, domainMax.y, domainMax.z)
        return lo...max(hi, lo)
    }
}

// MARK: - 3D table

/// A sampled 3D LUT in .cube order: red varies fastest, then green, then blue.
struct LUT3DTable: Equatable {
    var size: Int
    var domainMin: SIMD3<Float>
    var domainMax: SIMD3<Float>
    /// size³ output samples; see "index(r:g:b:)".
    var values: [SIMD3<Float>]

    @inline(__always)
    func index(r: Int, g: Int, b: Int) -> Int { r + size * (g + size * b) }

    subscript(r r: Int, g g: Int, b b: Int) -> SIMD3<Float> { values[index(r: r, g: g, b: b)] }

    /// Input RGB at lattice point (r, g, b).
    func inputValue(r: Int, g: Int, b: Int) -> SIMD3<Float> {
        let denom = Float(max(size - 1, 1))
        let t = SIMD3<Float>(Float(r), Float(g), Float(b)) / denom
        return domainMin + t * (domainMax - domainMin)
    }

    /// Per-channel minimum / maximum over finite outputs.
    var outputBounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .infinity)
        var hi = SIMD3<Float>(repeating: -.infinity)
        for v in values {
            for c in 0..<3 where v[c].isFinite {
                lo[c] = Swift.min(lo[c], v[c])
                hi[c] = Swift.max(hi[c], v[c])
            }
        }
        for c in 0..<3 where !lo[c].isFinite || !hi[c].isFinite {
            lo[c] = 0
            hi[c] = 1
        }
        return (lo, hi)
    }

    /// Lattice indices along one axis at which grid lines are drawn.
    ///
    /// Small cubes (≤ 17) draw every sample. Larger cubes draw a 9- or
    /// 13-line lattice so the deformation stays legible; the lines still
    /// pass through every cube sample along their length, so the curvature
    /// shown is exact. Indices are evenly spread and always include both ends.
    static func latticeLineIndices(forSize n: Int) -> [Int] {
        guard n > 1 else { return n == 1 ? [0] : [] }
        let lines: Int
        if n <= 17 { lines = n } else if n <= 33 { lines = 9 } else { lines = 13 }
        if lines == n { return Array(0..<n) }
        var out: [Int] = []
        out.reserveCapacity(lines)
        for i in 0..<lines {
            let v = Int((Double(i) * Double(n - 1) / Double(lines - 1)).rounded())
            if out.last != v { out.append(v) }
        }
        return out
    }
}

// MARK: - Helpers

enum LUTMath {
    static func finiteRange<S: Sequence>(_ values: S) -> ClosedRange<Float> where S.Element == Float {
        var lo = Float.infinity
        var hi = -Float.infinity
        for v in values where v.isFinite {
            lo = min(lo, v)
            hi = max(hi, v)
        }
        guard lo.isFinite, hi.isFinite else { return 0...1 }
        return lo...hi
    }
}

/// Line-oriented text helpers shared by the ASCII parsers.
enum LUTText {
    /// Decodes file bytes as UTF-8 (falling back to Latin-1) and drops a leading BOM.
    static func decode(_ data: Data) -> String {
        var text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    /// Lines with their 1-based numbers. LF, CRLF and (in files with no LF at all) CR end a line.
    /// Splits on UTF-8 bytes rather than Characters, which keeps 65³ cubes fast.
    static func lines(_ text: String) -> [(number: Int, text: Substring)] {
        let lf = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r")
        let utf8 = text.utf8
        let separator = utf8.contains(lf) ? lf : cr
        var out: [(Int, Substring)] = []
        var n = 0
        for slice in utf8.split(separator: separator, omittingEmptySubsequences: false) {
            n += 1
            var line = Substring(slice)
            if separator == lf, line.utf8.last == cr { line = Substring(line.utf8.dropLast()) }
            out.append((n, line))
        }
        return out
    }

    static func trim(_ s: Substring) -> Substring {
        var s = s
        while let f = s.first, f.isWhitespace || f == "\u{FEFF}" { s.removeFirst() }
        while let l = s.last, l.isWhitespace { s.removeLast() }
        return s
    }

    static func tokens(_ s: Substring) -> [Substring] {
        let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t"), comma = UInt8(ascii: ",")
        return s.utf8.split(whereSeparator: { $0 == space || $0 == tab || $0 == comma }).map { Substring($0) }
    }
}
