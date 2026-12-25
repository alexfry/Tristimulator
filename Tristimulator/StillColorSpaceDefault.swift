//
//  StillColorSpaceDefault.swift
//  Tristimulator
//
//  Repairs the source colour space saved for PQ and HLG stills before issue #7 was fixed.
//

import Foundation

enum StillColorSpaceDefault {

    /// First `sourceDefaultsRevision` saved with PQ and HLG tags being matched.
    private static let hdrTagRevision = 2

    /// Source space to restore for a still's saved settings.
    ///
    /// Before issue #7 was fixed, a PQ or HLG tag matched nothing and the image opened in
    /// the config's scene-linear space (ACEScg), which was then saved for that file. The
    /// settings don't record whether the user chose it, so that one value is treated as
    /// the old automatic pick and replaced with the space the tag names. Anything else,
    /// and anything saved since the fix, is the user's choice and is kept.
    /// - Parameters:
    ///   - saved: The settings being restored.
    ///   - imageTag: The image's colour space tag, if any.
    ///   - fallbackSpace: The space an unmatched tag falls back to (the scene-linear role).
    ///   - availableSpaces: Colour space names in the loaded config.
    static func restoredSourceSpace(saved: OCIOPipelineSettings,
                                    imageTag: String?,
                                    fallbackSpace: String?,
                                    availableSpaces: [String]) -> String {
        guard (saved.sourceDefaultsRevision ?? 0) < hdrTagRevision,
              saved.sourceSpace == fallbackSpace,
              let imageTag,
              ColorSpaceAliases.isRec2100(imageTag),
              let match = ColorSpaceAliases.findMatch(for: imageTag, in: availableSpaces)
        else { return saved.sourceSpace }
        return match
    }
}
