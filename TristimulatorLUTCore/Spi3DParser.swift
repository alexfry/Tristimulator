//
//  Spi3DParser.swift
//  TristimulatorLUTCore
//
//  Sony Pictures Imageworks .spi3d, following OpenColorIO's reader
//  (FileFormatSpi3D.cpp):
//
//      SPILUT 1.0
//      3 3
//      32 32 32
//      0 0 0 0.0 0.0 0.0
//      0 0 1 0.0 0.0 0.0323
//      ...
//
//  Line 1 must start with "SPILUT" (any case). Line 2 (the channel counts)
//  is read but not checked, as in OCIO. Line 3 is the grid size; OCIO only
//  accepts equal sizes from 2 to 129, and so do we. Each entry is
//  "rIdx gIdx bIdx rOut gOut bOut" with explicit indices, so entries may come
//  in any order. Lines that are not six fields with three integer indices
//  (blank lines, comments) are skipped, as in OCIO; reading stops once every
//  sample is defined. Out-of-range indices, duplicate entries, values that
//  are not numbers, and missing entries are errors. The input domain is [0, 1].
//

import Foundation

enum Spi3DParser {
    /// OCIO's Max3DLUTLength.
    static let maxSize = 129

    static func parse(data: Data) throws -> LUT3DTable {
        try parse(LUTText.decode(data))
    }

    static func parse(_ text: String) throws -> LUT3DTable {
        let lines = LUTText.lines(text)
        guard let first = lines.first, LUTText.trim(first.text).lowercased().hasPrefix("spilut") else {
            let found = lines.first.map { String(LUTText.trim($0.text).prefix(40)) } ?? ""
            throw LUTParseError("Not an SPI 3D LUT: expected 'SPILUT', found '\(found)'", line: 1)
        }
        guard lines.count >= 3 else { throw LUTParseError("Missing LUT size line", line: lines.count + 1) }

        let sizeTokens = LUTText.tokens(LUTText.trim(lines[2].text))
        guard sizeTokens.count >= 3,
              let rSize = Int(sizeTokens[0]), let gSize = Int(sizeTokens[1]), let bSize = Int(sizeTokens[2]) else {
            throw LUTParseError("Invalid LUT size, expected three integers", line: 3)
        }
        guard rSize == gSize, rSize == bSize else {
            throw LUTParseError("LUT size must be the same for all components (found \(rSize) \(gSize) \(bSize))", line: 3)
        }
        let n = rSize
        guard n >= 2, n <= maxSize else {
            throw LUTParseError("LUT size must be between 2 and \(maxSize) (found \(n))", line: 3)
        }

        let total = n * n * n
        var values = [SIMD3<Float>](repeating: SIMD3(repeating: .nan), count: total)
        var defined = [Bool](repeating: false, count: total)
        var remaining = total

        for (number, raw) in lines.dropFirst(3) {
            if remaining == 0 { break }
            let tokens = LUTText.tokens(LUTText.trim(raw))
            guard tokens.count >= 6,
                  let r = Int(tokens[0]), let g = Int(tokens[1]), let b = Int(tokens[2]) else { continue }
            guard let ro = Float(tokens[3]), let go = Float(tokens[4]), let bo = Float(tokens[5]) else {
                throw LUTParseError("Entry \(r) \(g) \(b) has a value that is not a number", line: number)
            }
            guard (0..<n).contains(r), (0..<n).contains(g), (0..<n).contains(b) else {
                throw LUTParseError("Entry \(r) \(g) \(b) falls outside the \(n)×\(n)×\(n) cube", line: number)
            }
            let i = r + n * (g + n * b)     // stored red-fastest, like .cube
            guard !defined[i] else {
                throw LUTParseError("Entry \(r) \(g) \(b) is specified more than once", line: number)
            }
            defined[i] = true
            values[i] = SIMD3(ro, go, bo)
            remaining -= 1
        }

        if remaining > 0 {
            let missing = defined.firstIndex(of: false) ?? 0
            let r = missing % n, g = (missing / n) % n, b = missing / (n * n)
            throw LUTParseError("Not enough entries: \(remaining) of \(total) missing (first missing: \(r) \(g) \(b))")
        }
        return LUT3DTable(size: n, domainMin: SIMD3(repeating: 0), domainMax: SIMD3(repeating: 1), values: values)
    }
}
