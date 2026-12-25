//
//  IOSImageDataTypes.swift
//  TristimulatoriOS
//
//  Mirror of the desktop ImageData / ImageMetadata value types (defined in
//  MetalEDRImageView.swift, which is macOS-only) used by ImageSequenceSource.
//

import Foundation
import Metal

struct ImageData: Equatable {
    let width: Int
    let height: Int
    let channels: Int
    let pixelData: Data
    let metadata: ImageMetadata
    let metalTexture: MTLTexture?
    /// Monotonic tag that distinguishes frames even when the same pool texture
    /// is reused (e.g. after an EXR layer change writes new pixels into an
    /// existing MTLTexture).  Defaults to 0 for non-sequence paths.
    var contentTag: UInt = 0
    
    // Custom Equatable implementation since MTLTexture doesn't conform to Equatable.
    // metalTexture IS compared by identity so that SwiftUI's NSViewRepresentable
    // diffing calls updateNSView (and sets needsDisplay=true) whenever the texture
    // changes — new video frame, new OCIO-processed still, exposure reset, etc.
    // Without this, consecutive video frames with identical metadata were considered
    // equal and SwiftUI skipped updateNSView entirely, blocking on-demand redraws.
    static func == (lhs: ImageData, rhs: ImageData) -> Bool {
        lhs.width == rhs.width &&
        lhs.height == rhs.height &&
        lhs.channels == rhs.channels &&
        lhs.pixelData == rhs.pixelData &&
        lhs.metadata == rhs.metadata &&
        lhs.contentTag == rhs.contentTag &&
        lhs.metalTexture === rhs.metalTexture  // identity: different texture → different frame
    }
}

struct ImageMetadata: Equatable {
    let colorSpace: String
    let bitDepth: Int
    let isHDR: Bool
    let maxLuminance: Float?
    let attributes: [String: String]
    var layerNames: [String] = []
    /// ACES Metadata File sidecar, if one was found alongside the image.
}

/// Represents a color transformation using OpenColorIO
struct ColorTransform: Equatable {
    let sourceColorSpace: String
    let destinationColorSpace: String
    let display: String?
    let view: String?
    /// Signature of the AMF look transforms folded into the display shader. Carried here
    /// so that toggling a look (which changes only the looks, not source/display/view)
    /// makes `ColorTransform` compare unequal and triggers a Metal redraw.
    var amfLookSig: String = ""
    /// Signature of the source-interpretation mode (colorspace vs. inverse display).
    /// Carried here so that toggling between Color Space and Inverse Display — which
    /// recompiles the OCIO kernel but produces identical source/display/view — still
    /// changes `ColorTransform` enough to trigger a Metal redraw on paused frames.
    var sourceModeSig: String = ""
}
