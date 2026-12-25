//
//  HDRStillColorSpaceTests.swift
//  TristimulatorTests
//
//  Issue #7: Rec.2020 PQ PNGs opened as ACEScg, because no alias matched the
//  "Rec.2100-PQ" tag. HLG had the same gap.
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Tristimulator

@Suite("HDR still colour space")
@MainActor
struct HDRStillColorSpaceTests {

    private static let pq = "Rec.2100-PQ - Display"
    private static let hlg = "Rec.2100-HLG - Display"

    private func loadConfig(_ name: String = "studio-config-v4.0.0_aces-v2.0_ocio-v2.5") throws -> OCIOConfig {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // TristimulatorTests/
            .deletingLastPathComponent()      // repo root
            .appendingPathComponent("OCIO/\(name).ocio")
            .path
        try #require(FileManager.default.fileExists(atPath: path), "missing \(path)")
        return try OCIOConfig(path: path)
    }

    // MARK: Alias matching

    @Test func pqTagsMatchThePQDisplaySpace() throws {
        let spaces = try loadConfig().colorSpaceNames()
        for tag in ["Rec.2100-PQ", "BT.2100 PQ", "rec2100_pq_display", "pq_rec2020_display",
                    "kCGColorSpaceITUR_2100_PQ", "kCGColorSpaceITUR_2020_PQ", "kCGColorSpaceITUR_2020_PQ_EOTF"] {
            #expect(ColorSpaceAliases.findMatch(for: tag, in: spaces) == Self.pq, "tag \(tag)")
        }
    }

    @Test func hlgTagsMatchTheHLGDisplaySpace() throws {
        let spaces = try loadConfig().colorSpaceNames()
        for tag in ["Rec.2100-HLG", "BT.2100 HLG", "rec2100_hlg_display", "hlg_rec2020_display",
                    "kCGColorSpaceITUR_2100_HLG", "kCGColorSpaceITUR_2020_HLG"] {
            #expect(ColorSpaceAliases.findMatch(for: tag, in: spaces) == Self.hlg, "tag \(tag)")
        }
    }

    @Test func sdrTagsAreUnaffected() throws {
        let spaces = try loadConfig().colorSpaceNames()
        #expect(ColorSpaceAliases.findMatch(for: "Rec.709", in: spaces) == "Rec.1886 Rec.709 - Display")
        #expect(ColorSpaceAliases.findMatch(for: "Display P3", in: spaces) == "Display P3 - Display")
        #expect(ColorSpaceAliases.findMatch(for: "lin_rec2020", in: spaces) == "Linear Rec.2020")
    }

    @Test func hdrTagsNeverPickAnOutputTransformOrTheOtherTransfer() throws {
        let spaces = ["Rec.2100", "Rec.2020", "Output - Rec.2100-PQ (1000 nits)", "Output - Rec.2100-HLG (1000 nits)"]
        #expect(ColorSpaceAliases.findMatch(for: "Rec.2100-PQ", in: spaces) == nil)
        #expect(ColorSpaceAliases.findMatch(for: "Rec.2100-HLG", in: spaces) == nil)
        #expect(ColorSpaceAliases.findMatch(for: "Rec.2100-PQ", in: [Self.hlg]) == nil)
        #expect(ColorSpaceAliases.findMatch(for: "Rec.2100-HLG", in: [Self.pq]) == nil)

        // The older bundled configs only have output transforms for these signals.
        let legacy = try loadConfig("ACES_v2.0.0_All").colorSpaceNames()
        #expect(ColorSpaceAliases.findMatch(for: "Rec.2100-PQ", in: legacy) == nil)
        #expect(ColorSpaceAliases.findMatch(for: "Rec.2100-HLG", in: legacy) == nil)
    }

    // MARK: Real files

    private func writePNG(colorSpace name: CFString, to url: URL) throws {
        let space = try #require(CGColorSpace(name: name))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 16,
                                             bytesPerRow: 0, space: space, bitmapInfo: info))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [0.5, 0.25, 0.75, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func pqAndHLGPNGsResolveFromTheirEmbeddedTag() throws {
        let spaces = try loadConfig().colorSpaceNames()
        for (name, expected) in [(CGColorSpace.itur_2100_PQ, Self.pq), (CGColorSpace.itur_2100_HLG, Self.hlg)] {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("issue7-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            try writePNG(colorSpace: name, to: url)

            let tag = try OpenImageIOBridge.readImage(atPath: url.path).spec.colorSpace
            #expect(ColorSpaceAliases.findMatch(for: tag, in: spaces) == expected, "tag \(tag)")
        }
    }

    // MARK: Saved settings
    //
    // A PQ or HLG image opened before the fix had ACEScg saved as its source space, and
    // restoring that would bring the bug straight back.

    private func restored(_ source: String, revision: Int?, tag: String?) throws -> String {
        let config = try loadConfig()
        return StillColorSpaceDefault.restoredSourceSpace(
            saved: OCIOPipelineSettings(sourceSpace: source, sourceDefaultsRevision: revision),
            imageTag: tag,
            fallbackSpace: config.sceneLinearColorSpace(),
            availableSpaces: config.colorSpaceNames())
    }

    @Test func preFixFallbackIsReplacedForHDRStills() throws {
        for revision in [nil, 1] {
            #expect(try restored("ACEScg", revision: revision, tag: "Rec.2100-PQ") == Self.pq)
            #expect(try restored("ACEScg", revision: revision, tag: "Rec.2100-HLG") == Self.hlg)
        }
    }

    @Test func otherSavedSpacesAreKept() throws {
        // Chosen since the fix.
        #expect(try restored("ACEScg", revision: MovieColorSpaceDefault.settingsRevision, tag: "Rec.2100-PQ") == "ACEScg")
        // Not the automatic fallback.
        #expect(try restored("ACES2065-1", revision: 1, tag: "Rec.2100-PQ") == "ACES2065-1")
        // Not a PQ or HLG image.
        #expect(try restored("ACEScg", revision: 1, tag: "sRGB") == "ACEScg")
        #expect(try restored("ACEScg", revision: 1, tag: "Linear") == "ACEScg")
        #expect(try restored("ACEScg", revision: 1, tag: nil) == "ACEScg")
    }
}
