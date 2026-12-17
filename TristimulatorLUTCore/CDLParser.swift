//
//  CDLParser.swift
//  TristimulatorLUTCore
//
//  ASC CDL XML: .cc (one <ColorCorrection>), .ccc (<ColorCorrectionCollection>)
//  and .cdl (<ColorDecisionList> of <ColorDecision>s). Every <ColorCorrection>
//  in the document becomes one CDLCorrection, in file order.
//
//  Element names are matched without any namespace prefix, so both
//  xmlns="urn:ASC:CDL:v1.01" files and prefixed (cdl:ColorCorrection) files read.
//

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// How the SOP and saturation results are clamped.
enum CDLStyle: Equatable {
    /// ASC CDL v1.2: clamp to [0, 1] after SOP and after saturation (OCIO's default "ASC" style).
    case asc
    /// No clamping; negative SOP results pass through without the power (OCIO's "noClamp" style).
    case noClamp
}

struct CDLCorrection: Equatable {
    var id: String?
    var slope = SIMD3<Double>(1, 1, 1)
    var offset = SIMD3<Double>(0, 0, 0)
    var power = SIMD3<Double>(1, 1, 1)
    var saturation: Double = 1
    var descriptions: [String] = []
    var inputDescription: String?
    var viewingDescription: String?
    var hasSOP = false
    var hasSaturation = false

    /// SOP for one channel (0 = R, 1 = G, 2 = B).
    func sop(_ x: Double, channel: Int, style: CDLStyle = .asc) -> Double {
        CDLMath.sop(x, slope: slope[channel], offset: offset[channel], power: power[channel], style: style)
    }

    /// Full ASC CDL: SOP per channel, then saturation about Rec.709 luma.
    func apply(_ rgb: SIMD3<Double>, style: CDLStyle = .asc) -> SIMD3<Double> {
        let s = SIMD3(sop(rgb.x, channel: 0, style: style),
                      sop(rgb.y, channel: 1, style: style),
                      sop(rgb.z, channel: 2, style: style))
        return CDLMath.saturate(s, saturation, style: style)
    }

    func isIdentity(tolerance: Double = 1e-9) -> Bool {
        let one = SIMD3<Double>(1, 1, 1)
        func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
            abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance && abs(a.z - b.z) <= tolerance
        }
        return near(slope, one) && near(offset, .zero) && near(power, one) && abs(saturation - 1) <= tolerance
    }
}

struct CDLDocument: Equatable {
    /// Root element name: "ColorCorrection", "ColorCorrectionCollection" or "ColorDecisionList".
    var rootElement: String
    var corrections: [CDLCorrection]
    /// Descriptions outside any ColorCorrection (collection / list level).
    var descriptions: [String] = []
    var inputDescription: String?
    var viewingDescription: String?
}

enum CDLMath {
    /// Rec.709 luma weights, as specified by the ASC CDL for saturation.
    static let rec709Luma = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    static func sop(_ x: Double, slope: Double, offset: Double, power: Double, style: CDLStyle) -> Double {
        let v = x * slope + offset
        switch style {
        case .asc:
            return pow(min(max(v, 0), 1), power)
        case .noClamp:
            return v > 0 ? pow(v, power) : v
        }
    }

    static func saturate(_ rgb: SIMD3<Double>, _ sat: Double, style: CDLStyle) -> SIMD3<Double> {
        let luma = (rgb * rec709Luma).sum()
        var out = SIMD3<Double>(repeating: luma) + sat * (rgb - SIMD3<Double>(repeating: luma))
        if style == .asc {
            out = SIMD3(min(max(out.x, 0), 1), min(max(out.y, 0), 1), min(max(out.z, 0), 1))
        }
        return out
    }
}

enum CDLParser {
    static func parse(data: Data) throws -> CDLDocument {
        let delegate = CDLXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        if let error = delegate.error { throw error }
        guard ok else {
            let line = parser.lineNumber > 0 ? parser.lineNumber : nil
            let reason = parser.parserError.map { ($0 as NSError).localizedDescription } ?? "unknown error"
            throw LUTParseError("Not valid XML (\(reason))", line: line)
        }
        guard let root = delegate.rootElement else { throw LUTParseError("Empty document") }
        guard !delegate.corrections.isEmpty else {
            throw LUTParseError("No <ColorCorrection> found in <\(root)>")
        }
        return CDLDocument(rootElement: root,
                           corrections: delegate.corrections,
                           descriptions: delegate.descriptions,
                           inputDescription: delegate.inputDescription,
                           viewingDescription: delegate.viewingDescription)
    }

    static func parse(_ text: String) throws -> CDLDocument {
        try parse(data: Data(text.utf8))
    }

    /// Whitespace- or comma-separated numbers, e.g. "1.0 0.98 1.02".
    static func numbers(_ text: String) -> [Double]? {
        let parts = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "," })
        var out: [Double] = []
        for p in parts {
            guard let d = Double(p), d.isFinite else { return nil }
            out.append(d)
        }
        return out
    }
}

private final class CDLXMLDelegate: NSObject, XMLParserDelegate {
    var rootElement: String?
    var corrections: [CDLCorrection] = []
    var descriptions: [String] = []
    var inputDescription: String?
    var viewingDescription: String?
    var error: LUTParseError?

    private var stack: [String] = []
    private var current: CDLCorrection?
    private var text = ""

    private static func localName(_ name: String) -> String {
        if let i = name.lastIndex(of: ":") { return String(name[name.index(after: i)...]) }
        return name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = Self.localName(elementName)
        if rootElement == nil { rootElement = name }
        stack.append(name)
        text = ""
        if name == "ColorCorrection" {
            if current != nil {
                fail("Nested <ColorCorrection>", parser)
                return
            }
            var cc = CDLCorrection()
            let id = attributeDict["id"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            cc.id = (id?.isEmpty ?? true) ? nil : id
            current = cc
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = Self.localName(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        defer { if !stack.isEmpty { stack.removeLast() } }

        switch name {
        case "Slope", "Offset", "Power":
            guard current != nil, stack.dropLast().last == "SOPNode" else { return }
            guard let n = CDLParser.numbers(value), n.count == 3 else {
                fail("<\(name)> needs three numbers, found '\(value)'", parser)
                return
            }
            let v = SIMD3(n[0], n[1], n[2])
            if name == "Slope" { current?.slope = v }
            if name == "Offset" { current?.offset = v }
            if name == "Power" { current?.power = v }
            current?.hasSOP = true
        case "Saturation":
            guard current != nil else { return }
            guard let n = CDLParser.numbers(value), n.count == 1 else {
                fail("<Saturation> needs one number, found '\(value)'", parser)
                return
            }
            current?.saturation = n[0]
            current?.hasSaturation = true
        case "Description":
            guard !value.isEmpty else { return }
            if current != nil { current?.descriptions.append(value) } else { descriptions.append(value) }
        case "InputDescription":
            guard !value.isEmpty else { return }
            if current != nil { current?.inputDescription = value } else { inputDescription = value }
        case "ViewingDescription":
            guard !value.isEmpty else { return }
            if current != nil { current?.viewingDescription = value } else { viewingDescription = value }
        case "ColorCorrection":
            if let cc = current { corrections.append(cc) }
            current = nil
        default:
            break
        }
    }

    private func fail(_ message: String, _ parser: XMLParser) {
        guard error == nil else { return }
        error = LUTParseError(message, line: parser.lineNumber > 0 ? parser.lineNumber : nil)
        parser.abortParsing()
    }
}
