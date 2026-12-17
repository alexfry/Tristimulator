//
//  CubeLUTParser.swift
//  TristimulatorLUTCore
//
//  Iridas / Adobe and DaVinci Resolve .cube files:
//    • 1D only     LUT_1D_SIZE N, N rows
//    • 3D only     LUT_3D_SIZE N, N³ rows, red fastest, then green, then blue
//    • Resolve 1D shaper + 3D cube in one file: the 1D rows come first
//  Domains: DOMAIN_MIN / DOMAIN_MAX (Iridas, per channel) and
//  LUT_1D_INPUT_RANGE / LUT_3D_INPUT_RANGE (Resolve, scalar min max).
//

import Foundation

struct CubeLUT: Equatable {
    var title: String?
    /// The 1D table: the whole LUT in a 1D-only file, or the Resolve shaper in a 1D + 3D file.
    var lut1D: LUT1DTable?
    var lut3D: LUT3DTable?

    /// A Resolve-style file carrying a 1D shaper ahead of the 3D cube.
    var hasShaper: Bool { lut1D != nil && lut3D != nil }
}

enum CubeLUTParser {
    static let max1DSize = 65_536
    static let max3DSize = 256

    static func parse(data: Data) throws -> CubeLUT {
        try parse(LUTText.decode(data))
    }

    static func parse(_ text: String) throws -> CubeLUT {
        var title: String?
        var size1D: Int?
        var size3D: Int?
        var domainMin: SIMD3<Float>?
        var domainMax: SIMD3<Float>?
        var range1D: (Float, Float)?
        var range3D: (Float, Float)?
        var rows: [SIMD3<Float>] = []
        var firstDataLine: Int?

        for (number, raw) in LUTText.lines(text) {
            let line = LUTText.trim(raw)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let tokens = LUTText.tokens(line)
            guard let head = tokens.first else { continue }

            // Data rows start with a number ("nan" and "inf" parse as numbers too).
            if Float(head) != nil {
                guard size1D != nil || size3D != nil else {
                    throw LUTParseError("Data before LUT_1D_SIZE or LUT_3D_SIZE", line: number)
                }
                guard tokens.count == 3 else {
                    throw LUTParseError("Expected 3 values per row, found \(tokens.count)", line: number)
                }
                guard let r = Float(tokens[0]), let g = Float(tokens[1]), let b = Float(tokens[2]) else {
                    throw LUTParseError("Row contains a value that is not a number", line: number)
                }
                if firstDataLine == nil { firstDataLine = number }
                rows.append(SIMD3(r, g, b))
                continue
            }

            let keyword = head.uppercased()
            let isShapeKeyword = keyword.hasPrefix("LUT_") || keyword.hasPrefix("DOMAIN_")
            if isShapeKeyword, firstDataLine != nil {
                throw LUTParseError("\(keyword) appears after the table data started", line: number)
            }

            switch keyword {
            case "TITLE":
                title = parseTitle(line.dropFirst(head.count))
            case "LUT_1D_SIZE":
                size1D = try parseSize(tokens, number, keyword, maximum: max1DSize)
            case "LUT_3D_SIZE":
                size3D = try parseSize(tokens, number, keyword, maximum: max3DSize)
            case "DOMAIN_MIN":
                domainMin = try parseTriple(tokens, number, keyword)
            case "DOMAIN_MAX":
                domainMax = try parseTriple(tokens, number, keyword)
            case "LUT_1D_INPUT_RANGE":
                range1D = try parsePair(tokens, number, keyword)
            case "LUT_3D_INPUT_RANGE":
                range3D = try parsePair(tokens, number, keyword)
            default:
                // Other keywords (e.g. LUT_IN_VIDEO_RANGE, LUT_OUT_VIDEO_RANGE) don't change the shape.
                continue
            }
        }

        guard size1D != nil || size3D != nil else {
            throw LUTParseError("No LUT_1D_SIZE or LUT_3D_SIZE found")
        }

        let n1 = size1D ?? 0
        let n3 = size3D ?? 0
        let expected = n1 + n3 * n3 * n3
        guard rows.count == expected else {
            var shape: [String] = []
            if let size1D { shape.append("1D \(size1D)") }
            if let size3D { shape.append("3D \(size3D)³") }
            throw LUTParseError("Expected \(expected) rows for \(shape.joined(separator: " + ")), found \(rows.count)",
                                line: firstDataLine)
        }

        let unit = (SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
        let explicitDomain: (SIMD3<Float>, SIMD3<Float>)? =
            (domainMin != nil || domainMax != nil)
            ? (domainMin ?? unit.0, domainMax ?? unit.1)
            : nil

        var result = CubeLUT(title: title)

        if let size1D {
            // A shaper / 1D table takes DOMAIN_* (Iridas) unless LUT_1D_INPUT_RANGE (Resolve) is given.
            let domain = range1D.map { (SIMD3<Float>(repeating: $0.0), SIMD3<Float>(repeating: $0.1)) }
                ?? explicitDomain ?? unit
            try validateDomain(domain, "1D")
            result.lut1D = LUT1DTable(domainMin: domain.0, domainMax: domain.1,
                                      components: 3, values: Array(rows[0..<size1D]))
        }

        if let size3D {
            // With a shaper present, DOMAIN_* describes the shaper's input, so the cube
            // only takes LUT_3D_INPUT_RANGE; a 3D-only file takes either.
            let domain = range3D.map { (SIMD3<Float>(repeating: $0.0), SIMD3<Float>(repeating: $0.1)) }
                ?? (size1D == nil ? explicitDomain : nil) ?? unit
            try validateDomain(domain, "3D")
            result.lut3D = LUT3DTable(size: size3D, domainMin: domain.0, domainMax: domain.1,
                                      values: Array(rows[n1...]))
        }

        return result
    }

    // MARK: - Pieces

    private static func parseTitle(_ rest: Substring) -> String? {
        var t = LUTText.trim(rest)
        if t.hasPrefix("\"") { t = t.dropFirst() }
        if t.hasSuffix("\"") { t = t.dropLast() }
        let s = String(t)
        return s.isEmpty ? nil : s
    }

    private static func parseSize(_ tokens: [Substring], _ line: Int, _ keyword: String, maximum: Int) throws -> Int {
        guard tokens.count == 2, let n = Int(tokens[1]) else {
            throw LUTParseError("\(keyword) needs one integer", line: line)
        }
        guard n >= 2, n <= maximum else {
            throw LUTParseError("\(keyword) \(n) is outside 2…\(maximum)", line: line)
        }
        return n
    }

    private static func parseTriple(_ tokens: [Substring], _ line: Int, _ keyword: String) throws -> SIMD3<Float> {
        guard tokens.count == 4,
              let a = Float(tokens[1]), let b = Float(tokens[2]), let c = Float(tokens[3]),
              a.isFinite, b.isFinite, c.isFinite else {
            throw LUTParseError("\(keyword) needs three numbers", line: line)
        }
        return SIMD3(a, b, c)
    }

    private static func parsePair(_ tokens: [Substring], _ line: Int, _ keyword: String) throws -> (Float, Float) {
        guard tokens.count == 3, let a = Float(tokens[1]), let b = Float(tokens[2]),
              a.isFinite, b.isFinite else {
            throw LUTParseError("\(keyword) needs two numbers", line: line)
        }
        return (a, b)
    }

    private static func validateDomain(_ d: (SIMD3<Float>, SIMD3<Float>), _ label: String) throws {
        for c in 0..<3 where !(d.1[c] > d.0[c]) {
            throw LUTParseError("\(label) domain maximum must be greater than its minimum")
        }
    }
}
