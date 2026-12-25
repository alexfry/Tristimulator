//
//  MovieColorSpaceDefault.swift
//  Tristimulator
//
//  Picks the OCIO source colour space a newly opened movie starts in.
//
//  Order of preference:
//    1. Explicit colour tags in the file (nclx / colr: transfer function and
//       primaries) that name a specific encoding such as PQ, HLG, sRGB, linear
//       or a plain gamma.
//    2. The OCIO config's file rules for the movie's path (the ACES studio
//       config maps .mp4 / .mov / .mxf to "Rec.1886 Rec.709 - Display"),
//       ignoring a match on the config's Default rule only.
//    3. A generic Rec.709 hint, which ColorSpaceAliases resolves to a BT.1886
//       space rather than the first space whose name contains "Rec.709".
//
//  A file tagged with the BT.709 transfer function is treated as generic,
//  because BT.709 video is displayed with BT.1886 (gamma 2.4) and the file
//  rule already says that.
//

import CoreVideo
import Foundation

enum MovieColorSpaceDefault {

    /// Colour tags read from a movie's video format description. Values are the
    /// CoreVideo string constants (for example `kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ`).
    struct Tags: Equatable {
        var primaries: String?
        var transfer: String?
        /// Gamma level, only meaningful when `transfer` is `UseGamma`.
        var gamma: Double?

        init(primaries: String? = nil, transfer: String? = nil, gamma: Double? = nil) {
            self.primaries = primaries
            self.transfer = transfer
            self.gamma = gamma
        }
    }

    /// Stored in `OCIOPipelineSettings.sourceDefaultsRevision` on every save.
    /// Settings without it were saved before issue #9 was fixed; settings below 2 were
    /// saved before issue #7 was fixed (see `StillColorSpaceDefault`).
    static let settingsRevision = 2

    /// The space untagged Rec.709 movies were wrongly given before issue #9 was fixed.
    static let legacyAutoPick = "Gamma 2.2 Rec.709 - Display"

    /// Hint used when neither tags, file rules nor aliases find anything.
    static let genericHint = "Rec.709"

    private static let rec1886Spaces = ["Rec.1886 Rec.709 - Display", "Gamma 2.4 Encoded Rec.709"]

    /// OCIO colour space names implied by explicit tags, most specific first.
    /// Empty when the tags are missing or only say "Rec.709".
    static func candidates(for tags: Tags) -> [String] {
        guard let transfer = tags.transfer else { return [] }
        let primaries = tags.primaries

        let pq        = kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
        let hlg       = kCVImageBufferTransferFunction_ITU_R_2100_HLG as String
        let srgb      = kCVImageBufferTransferFunction_sRGB as String
        let linear    = kCVImageBufferTransferFunction_Linear as String
        let useGamma  = kCVImageBufferTransferFunction_UseGamma as String
        let p3d65     = kCVImageBufferColorPrimaries_P3_D65 as String
        let rec2020   = kCVImageBufferColorPrimaries_ITU_R_2020 as String

        switch transfer {
        case pq:
            return primaries == p3d65
                ? ["ST2084-P3-D65 - Display", "Rec.2100-PQ - Display"]
                : ["Rec.2100-PQ - Display"]
        case hlg:
            return ["Rec.2100-HLG - Display"]
        case srgb:
            return primaries == p3d65
                ? ["Display P3 - Display", "sRGB Encoded P3-D65"]
                : ["sRGB - Display", "sRGB Encoded Rec.709 (sRGB)"]
        case linear:
            if primaries == p3d65 { return ["Linear P3-D65"] }
            if primaries == rec2020 { return ["Linear Rec.2020"] }
            return ["Linear Rec.709 (sRGB)"]
        case useGamma:
            // Only Rec.709-primaried gamma spaces exist in the bundled configs.
            guard primaries == nil || primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String),
                  let gamma = tags.gamma else { return [] }
            if abs(gamma - 2.2) < 0.05 { return ["Gamma 2.2 Rec.709 - Display", "Gamma 2.2 Encoded Rec.709"] }
            if abs(gamma - 2.4) < 0.05 { return rec1886Spaces }
            if abs(gamma - 1.8) < 0.05 { return ["Gamma 1.8 Encoded Rec.709"] }
            return []
        default:
            // BT.709 / BT.2020 SDR transfer or an unknown tag: no override.
            return []
        }
    }

    /// The source colour space to start a movie in, or nil when none fits the config.
    /// - Parameters:
    ///   - tags: Colour tags read from the file, if any.
    ///   - fileRuleSpace: Colour space from the config's file rules for this path,
    ///     nil when only the Default rule matched.
    ///   - availableSpaces: Colour space names in the loaded config.
    static func resolve(tags: Tags?, fileRuleSpace: String?, availableSpaces: [String]) -> String? {
        if let tags {
            if let tagged = candidates(for: tags).first(where: { availableSpaces.contains($0) }) {
                return tagged
            }
        }
        if let fileRuleSpace, availableSpaces.contains(fileRuleSpace) {
            return fileRuleSpace
        }
        return ColorSpaceAliases.findMatch(for: genericHint, in: availableSpaces)
    }

    /// Source space to restore for a movie's saved settings.
    ///
    /// Settings saved before issue #9 was fixed (no `sourceDefaultsRevision`) recorded
    /// whatever the source picker held, and for an untagged Rec.709 movie that was the
    /// wrong automatic pick "Gamma 2.2 Rec.709 - Display". The settings don't record
    /// whether the user chose it, so that one value is treated as the old automatic
    /// pick and replaced with the movie's current default. Anything else, and anything
    /// saved since the fix, is the user's choice and is kept.
    /// - Parameters:
    ///   - saved: The settings being restored.
    ///   - movieDefault: The movie's resolved default source space; nil for stills.
    ///   - availableSpaces: Colour space names in the loaded config.
    static func restoredSourceSpace(saved: OCIOPipelineSettings,
                                    movieDefault: String?,
                                    availableSpaces: [String]) -> String {
        guard saved.sourceDefaultsRevision == nil,
              saved.sourceSpace == legacyAutoPick,
              let movieDefault, movieDefault != legacyAutoPick,
              availableSpaces.contains(movieDefault) else { return saved.sourceSpace }
        return movieDefault
    }
}
