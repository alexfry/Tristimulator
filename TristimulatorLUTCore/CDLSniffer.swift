//
//  CDLSniffer.swift
//  TristimulatorLUTCore
//
//  macOS types every .cc file as public.c-plus-plus-source (alongside .cpp,
//  .cxx, .cp and .c++), so the Quick Look extension claims that type and
//  uses this check to tell an ASC Color Correction file from C++ source.
//

import Foundation

enum CDLSniffer {
    /// File extensions macOS maps to public.c-plus-plus-source.
    static let cppSourceExtensions: Set<String> = ["cc", "cpp", "cxx", "cp", "c++"]

    /// How many leading bytes "looksLikeCDL" inspects.
    static let sniffLength = 1024

    /// True when the leading bytes are ASC CDL XML: after an optional UTF-8 BOM,
    /// whitespace, an XML declaration, comments and other "<!" / "<?" declarations,
    /// the first element is ColorCorrection, ColorCorrectionCollection or
    /// ColorDecisionList (case-insensitive).
    static func looksLikeCDL(_ data: Data) -> Bool {
        let head = data.prefix(sniffLength)
        // Latin-1 decodes any bytes, and the markup we look for is ASCII.
        guard let decoded = String(data: head, encoding: .isoLatin1) else { return false }
        var s = Substring(decoded)
        if s.hasPrefix("\u{EF}\u{BB}\u{BF}") { s = s.dropFirst(3) }      // UTF-8 BOM read as Latin-1
        while true {
            s = s.drop(while: { $0.isWhitespace })
            if s.hasPrefix("<!--") {
                guard let end = s.range(of: "-->") else { return false }
                s = s[end.upperBound...]
            } else if s.hasPrefix("<?") {
                guard let end = s.range(of: "?>") else { return false }
                s = s[end.upperBound...]
            } else if s.hasPrefix("<!") {
                guard let end = s.firstIndex(of: ">") else { return false }
                s = s[s.index(after: end)...]
            } else {
                break
            }
        }
        let lower = s.prefix(32).lowercased()
        return lower.hasPrefix("<colorcorrection") || lower.hasPrefix("<colordecisionlist")
    }
}
