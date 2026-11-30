//
//  MovieColorSpaceDefaultTests.swift
//  TristimulatorTests
//
//  Issue #9: an untagged Rec.709 / BT.1886 movie opened as "Gamma 2.2 Rec.709 - Display".
//  Verifies the movie source-space default and the generic Rec.709 alias against the
//  bundled ACES studio config, whose Movies file rule maps .mp4 / .mov / .mxf to
//  "Rec.1886 Rec.709 - Display".
//

import Testing
import Foundation
import CoreVideo
@testable import Tristimulator

@Suite("Movie colour space default")
@MainActor
struct MovieColorSpaceDefaultTests {

    private static let rec1886 = "Rec.1886 Rec.709 - Display"
    private static let gamma22 = "Gamma 2.2 Rec.709 - Display"

    private var configPath: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // TristimulatorTests/
            .deletingLastPathComponent()      // repo root
            .appendingPathComponent("OCIO/studio-config-v4.0.0_aces-v2.0_ocio-v2.5.ocio")
            .path
    }

    private func loadConfig() throws -> OCIOConfig {
        try #require(FileManager.default.fileExists(atPath: configPath), "missing \(configPath)")
        return try OCIOConfig(path: configPath)
    }

    // MARK: Alias matching

    @Test func genericRec709HintPrefersBT1886() throws {
        let spaces = try loadConfig().colorSpaceNames()
        // The bug: Gamma 2.2 is listed before Rec.1886 and used to win a substring match.
        let g22 = try #require(spaces.firstIndex(of: Self.gamma22))
        let r1886 = try #require(spaces.firstIndex(of: Self.rec1886))
        #expect(g22 < r1886)

        for hint in ["Rec.709", "rec709", "Rec 709", "BT.709", "bt709", "rec_709"] {
            #expect(ColorSpaceAliases.findMatch(for: hint, in: spaces) == Self.rec1886, "hint \(hint)")
        }
    }

    @Test func genericRec709NeverPicksAnotherTransfer() {
        // A config without a BT.1886 or gamma 2.4 space: the contains match must skip
        // spaces that name a different transfer function.
        let spaces = ["Gamma 2.2 Rec.709 - Display", "sRGB Encoded Rec.709 (sRGB)",
                      "Linear Rec.709 (sRGB)", "Rec.709 - Curve", "Utility - Rec.709 - Camera"]
        #expect(ColorSpaceAliases.findMatch(for: "Rec.709", in: spaces) == "Utility - Rec.709 - Camera")
        #expect(ColorSpaceAliases.findMatch(for: "Rec.709", in: Array(spaces.prefix(4))) == nil)
    }

    @Test func specificNamesStillMatchExactly() throws {
        let spaces = try loadConfig().colorSpaceNames()
        #expect(ColorSpaceAliases.findMatch(for: Self.gamma22, in: spaces) == Self.gamma22)
        #expect(ColorSpaceAliases.findMatch(for: "lin_rec709", in: spaces) == "Linear Rec.709 (sRGB)")
    }

    // MARK: File rules

    @Test func moviesFileRuleIsHonoured() throws {
        let config = try loadConfig()
        for name in ["clip.mp4", "clip.MOV", "/Volumes/A/clip.mxf"] {
            #expect(config.colorSpaceFromFileRules(forPath: name) == Self.rec1886, "\(name)")
        }
        #expect(config.colorSpaceFromFileRules(forPath: "plate.exr") == "ACES2065-1")
        // Only the Default rule matches: no answer, so a .m4v does not become sRGB - Display.
        #expect(config.colorSpaceFromFileRules(forPath: "clip.m4v") == nil)
    }

    // MARK: Movie default

    @Test func untaggedMovieOpensAsBT1886() throws {
        let config = try loadConfig()
        let spaces = config.colorSpaceNames()
        for name in ["clip.mp4", "clip.mov", "clip.m4v"] {
            let resolved = MovieColorSpaceDefault.resolve(
                tags: nil,
                fileRuleSpace: config.colorSpaceFromFileRules(forPath: name),
                availableSpaces: spaces)
            #expect(resolved == Self.rec1886, "\(name)")
        }
    }

    @Test func bt709TaggedMovieOpensAsBT1886() throws {
        let config = try loadConfig()
        let tags = MovieColorSpaceDefault.Tags(
            primaries: kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
            transfer: kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        let resolved = MovieColorSpaceDefault.resolve(
            tags: tags,
            fileRuleSpace: config.colorSpaceFromFileRules(forPath: "clip.mov"),
            availableSpaces: config.colorSpaceNames())
        #expect(resolved == Self.rec1886)
    }

    @Test func explicitTransferTagsWinOverFileRule() throws {
        let config = try loadConfig()
        let spaces = config.colorSpaceNames()
        let rule = config.colorSpaceFromFileRules(forPath: "clip.mov")
        func resolve(_ tags: MovieColorSpaceDefault.Tags) -> String? {
            MovieColorSpaceDefault.resolve(tags: tags, fileRuleSpace: rule, availableSpaces: spaces)
        }
        let p709 = kCVImageBufferColorPrimaries_ITU_R_709_2 as String
        let p2020 = kCVImageBufferColorPrimaries_ITU_R_2020 as String
        let pP3 = kCVImageBufferColorPrimaries_P3_D65 as String

        #expect(resolve(.init(primaries: p2020, transfer: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)) == "Rec.2100-PQ - Display")
        #expect(resolve(.init(primaries: pP3, transfer: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)) == "ST2084-P3-D65 - Display")
        #expect(resolve(.init(primaries: p2020, transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)) == "Rec.2100-HLG - Display")
        #expect(resolve(.init(primaries: p709, transfer: kCVImageBufferTransferFunction_UseGamma as String, gamma: 2.2)) == Self.gamma22)
        #expect(resolve(.init(primaries: p709, transfer: kCVImageBufferTransferFunction_sRGB as String)) == "sRGB - Display")
        #expect(resolve(.init(primaries: pP3, transfer: kCVImageBufferTransferFunction_sRGB as String)) == "Display P3 - Display")
        #expect(resolve(.init(primaries: p709, transfer: kCVImageBufferTransferFunction_Linear as String)) == "Linear Rec.709 (sRGB)")
    }
}
