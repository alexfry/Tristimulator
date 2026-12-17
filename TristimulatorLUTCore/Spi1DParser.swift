//
//  Spi1DParser.swift
//  TristimulatorLUTCore
//
//  Sony Pictures Imageworks .spi1d, following OpenColorIO's reader:
//
//      Version 1
//      From -7.5 3.7555555555555555
//      Length 4096
//      Components 1
//      {
//          0.031525943963232252
//          ...
//      }
//
//  One entry per line. Components 1 is replicated to R, G, B; Components 2
//  fills R, G and sets B to 0 (as OCIO does); Components 3 is R, G, B.
//

import Foundation

enum Spi1DParser {
    static let maxLength = 1 << 24

    static func parse(data: Data) throws -> LUT1DTable {
        try parse(LUTText.decode(data))
    }

    static func parse(_ text: String) throws -> LUT1DTable {
        var version: Int?
        var from: (Float, Float) = (0, 1)
        var length: Int?
        var components: Int?
        var inData = false
        var closed = false
        var values: [SIMD3<Float>] = []

        for (number, raw) in LUTText.lines(text) {
            let line = LUTText.trim(raw)
            if line.isEmpty { continue }

            if !inData {
                if line.hasPrefix("{") {
                    guard version != nil else { throw LUTParseError("Missing 'Version' tag", line: number) }
                    guard let length else { throw LUTParseError("Missing 'Length' tag", line: number) }
                    guard components != nil else { throw LUTParseError("Missing 'Components' tag", line: number) }
                    values.reserveCapacity(length)
                    inData = true
                    continue
                }
                let tokens = LUTText.tokens(line)
                switch tokens.first.map({ String($0) }) {
                case "Version":
                    guard tokens.count == 2, let v = Int(tokens[1]) else {
                        throw LUTParseError("Invalid 'Version' tag", line: number)
                    }
                    guard v == 1 else { throw LUTParseError("Only spi1d version 1 is supported", line: number) }
                    version = v
                case "From":
                    guard tokens.count == 3, let a = Float(tokens[1]), let b = Float(tokens[2]),
                          a.isFinite, b.isFinite else {
                        throw LUTParseError("Invalid 'From' tag", line: number)
                    }
                    guard b > a else { throw LUTParseError("'From' maximum must be greater than its minimum", line: number) }
                    from = (a, b)
                case "Length":
                    guard tokens.count == 2, let n = Int(tokens[1]) else {
                        throw LUTParseError("Invalid 'Length' tag", line: number)
                    }
                    guard n >= 2, n <= maxLength else {
                        throw LUTParseError("'Length' must be between 2 and \(maxLength)", line: number)
                    }
                    length = n
                case "Components":
                    guard tokens.count == 2, let n = Int(tokens[1]), (1...3).contains(n) else {
                        throw LUTParseError("'Components' must be 1, 2 or 3", line: number)
                    }
                    components = n
                default:
                    continue    // unknown header lines are ignored, as in OCIO
                }
                continue
            }

            if line.hasPrefix("}") { closed = true; break }

            let tokens = LUTText.tokens(line)
            let comps = components ?? 1
            guard tokens.count == comps else {
                throw LUTParseError("Expected \(comps) value\(comps == 1 ? "" : "s") per entry, found \(tokens.count)", line: number)
            }
            var v = [Float](repeating: 0, count: comps)
            for i in 0..<comps {
                guard let f = Float(tokens[i]) else {
                    throw LUTParseError("Entry contains a value that is not a number", line: number)
                }
                v[i] = f
            }
            if values.count >= (length ?? 0) {
                throw LUTParseError("More entries than 'Length' \(length ?? 0)", line: number)
            }
            switch comps {
            case 1:  values.append(SIMD3(repeating: v[0]))
            case 2:  values.append(SIMD3(v[0], v[1], 0))
            default: values.append(SIMD3(v[0], v[1], v[2]))
            }
        }

        guard inData else { throw LUTParseError("No '{' data block found") }
        guard closed else { throw LUTParseError("Data block is not closed with '}'") }
        guard let length, let components, values.count == length else {
            throw LUTParseError("Expected \(length ?? 0) entries, found \(values.count)")
        }
        return LUT1DTable(domainMin: SIMD3(repeating: from.0),
                          domainMax: SIMD3(repeating: from.1),
                          components: components,
                          values: values)
    }
}
