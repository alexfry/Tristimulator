//
//  SpiMtxParser.swift
//  TristimulatorLUTCore
//
//  Sony Pictures Imageworks .spimtx: 12 whitespace-separated numbers, a 3×4
//  affine matrix written row by row (m00 m01 m02 o0 / m10 m11 m12 o1 / ...).
//
//  As in OpenColorIO's reader, the offset column is stored in 16-bit code
//  values, so the applied offset is the file value / 65535.
//

import Foundation

struct SpiMatrix: Equatable {
    /// The 3×3 linear part, one SIMD3 per row.
    var rows: [SIMD3<Double>]
    /// Offset column exactly as written in the file (16-bit code values).
    var rawOffset: SIMD3<Double>

    static let offsetScale = 65535.0

    /// Offset as applied to normalised RGB (file value / 65535).
    var offset: SIMD3<Double> { rawOffset / Self.offsetScale }

    /// out = M · rgb + offset
    func apply(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3((rows[0] * rgb).sum(), (rows[1] * rgb).sum(), (rows[2] * rgb).sum()) + offset
    }

    /// Column "j" of M: where pure red (0), green (1) or blue (2) lands, before the offset.
    func column(_ j: Int) -> SIMD3<Double> { SIMD3(rows[0][j], rows[1][j], rows[2][j]) }

    var determinant: Double {
        let a = rows[0], b = rows[1], c = rows[2]
        return a.x * (b.y * c.z - b.z * c.y)
             - a.y * (b.x * c.z - b.z * c.x)
             + a.z * (b.x * c.y - b.y * c.x)
    }

    /// Row sums; all 1 means equal-energy white maps to itself (before the offset).
    var rowSums: SIMD3<Double> { SIMD3(rows[0].sum(), rows[1].sum(), rows[2].sum()) }

    func isIdentity(tolerance: Double = 1e-7) -> Bool {
        for i in 0..<3 {
            for j in 0..<3 where abs(rows[i][j] - (i == j ? 1 : 0)) > tolerance { return false }
        }
        return isOffsetZero(tolerance: tolerance)
    }

    func isOffsetZero(tolerance: Double = 1e-7) -> Bool {
        abs(offset.x) <= tolerance && abs(offset.y) <= tolerance && abs(offset.z) <= tolerance
    }

    var preservesWhite: Bool {
        let s = rowSums
        return abs(s.x - 1) < 1e-4 && abs(s.y - 1) < 1e-4 && abs(s.z - 1) < 1e-4
    }
}

enum SpiMtxParser {
    static func parse(data: Data) throws -> SpiMatrix {
        try parse(LUTText.decode(data))
    }

    static func parse(_ text: String) throws -> SpiMatrix {
        let tokens = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard tokens.count == 12 else {
            throw LUTParseError(".spimtx must contain 12 numbers, found \(tokens.count)")
        }
        var v = [Double](repeating: 0, count: 12)
        for (i, t) in tokens.enumerated() {
            guard let d = Double(t), d.isFinite else {
                throw LUTParseError("'\(t)' is not a number")
            }
            v[i] = d
        }
        return SpiMatrix(rows: [SIMD3(v[0], v[1], v[2]),
                                SIMD3(v[4], v[5], v[6]),
                                SIMD3(v[8], v[9], v[10])],
                         rawOffset: SIMD3(v[3], v[7], v[11]))
    }
}
