//
//  IOSImageEngine.swift
//  TristimulatoriOS
//

import Foundation
import Metal
import Observation
import simd
import UIKit
import AVFoundation
import CoreGraphics

enum IOSViewChannel: String, CaseIterable, Identifiable {
    case rgb = "RGB"
    case red = "R"
    case green = "G"
    case blue = "B"
    case alpha = "A"
    case luma = "Y"

    var id: String { rawValue }

    /// Desktop Image-menu wording.
    var menuTitle: String {
        switch self {
        case .rgb:   return "RGB"
        case .red:   return "Red Channel"
        case .green: return "Green Channel"
        case .blue:  return "Blue Channel"
        case .alpha: return "Alpha Channel"
        case .luma:  return "Luminance"
        }
    }

    /// Desktop ChannelIndicator letter ("" for normal RGB).
    var indicatorLabel: String {
        switch self {
        case .rgb:   return ""
        case .red:   return "R"
        case .green: return "G"
        case .blue:  return "B"
        case .alpha: return "A"
        case .luma:  return "Y"
        }
    }

    var mask: SIMD4<Float> {
        switch self {
        case .rgb:   return SIMD4<Float>(1, 1, 1, 0)
        case .red:   return SIMD4<Float>(1, 0, 0, 0)
        case .green: return SIMD4<Float>(0, 1, 0, 0)
        case .blue:  return SIMD4<Float>(0, 0, 1, 0)
        case .alpha: return SIMD4<Float>(0, 0, 0, 1)
        case .luma:  return SIMD4<Float>(0.2126, 0.7152, 0.0722, 0)
        }
    }
}

struct IOSImageInfo {
    let filename: String
    let fileURL: URL?
    let width: Int
    let height: Int
    let channels: Int
    let bitDepth: Int
    let detectedColorSpace: String
    let isHDR: Bool
    let layerNames: [String]
    let attributes: [String: String]
}

@MainActor
@Observable
final class IOSImageEngine {
    let device: MTLDevice?
    let gpuProcessor: OCIOGPUProcessor?

    private(set) var ocioConfig: OCIOConfig?
    private(set) var ocioConfigName: String = "None"
    private(set) var ocioVersion: String = OpenColorIOBridge.version()

    private(set) var availableColorSpaces: [String] = []
    private(set) var availableDisplays: [String] = []
    private(set) var availableViews: [String] = []

    var selectedInputSpace: String = "" {
        didSet {
            if selectedInputSpace != oldValue {
                rebuildPipeline()
            }
        }
    }

    var selectedDisplay: String = "" {
        didSet {
            if selectedDisplay != oldValue {
                refreshViewsForDisplay()
                rebuildPipeline()
            }
        }
    }

    var selectedView: String = "" {
        didSet {
            if selectedView != oldValue {
                rebuildPipeline()
            }
        }
    }

    /// Working Space node (desktop "Intermediate Color Space").
    var selectedWorkingSpace: String = ""

    /// Source node mode: Color Space vs Inverse Display (desktop SourceTransformMode).
    var sourceInverseDisplayMode: Bool = false {
        didSet { if sourceInverseDisplayMode != oldValue { rebuildPipeline() } }
    }
    var sourceInverseDisplay: String = "" {
        didSet {
            if sourceInverseDisplay != oldValue {
                if let cfg = ocioConfig {
                    let v = cfg.defaultView(forDisplay: sourceInverseDisplay)
                    sourceInverseView = v.isEmpty ? (cfg.viewNames(forDisplay: sourceInverseDisplay).first ?? "") : v
                }
                rebuildPipeline()
            }
        }
    }
    var sourceInverseView: String = "" {
        didSet { if sourceInverseView != oldValue { rebuildPipeline() } }
    }

    /// Display node mode: Config vs ACES2 (desktop dynamicACES2Mode).
    /// Desktop default: Dynamic ACES 2.0 on (OCIOSettingsStore default / built-in config).
    var dynamicACES2Mode: Bool = true {
        didSet {
            if dynamicACES2Mode != oldValue {
                selectedMetalColorSpace = dynamicACES2Mode ? "extendedDisplayP3" : DisplaySurfaceMapping.shared.surface(forDisplay: selectedDisplay)
                rebuildPipeline()
            }
        }
    }
    var dynamicACES2AutoNits: Bool = true {
        didSet { if dynamicACES2AutoNits != oldValue { rebuildPipeline() } }
    }
    var dynamicACES2TargetNits: Float = 1000.0
    private(set) var dynamicACES2PeakNits: Float = 100.0
    /// EDR headroom used by the last auto-nits ACES2 build (desktop lastKnownEDR).
    private var lastACES2EDR: Float = 0

    /// Integer peak nits that the ACES2 transform uses (OCIO requires a whole number).
    var effectiveACES2PeakNits: Float {
        if dynamicACES2AutoNits {
            return max(100.0, (Float(currentEDRHeadroom) * 100.0).rounded())
        }
        return min(10000.0, max(100.0, dynamicACES2TargetNits.rounded()))
    }
    var dynamicACES2Gamut: IOSACES2Gamut = .p3d65 {
        didSet { if dynamicACES2Gamut != oldValue { rebuildPipeline() } }
    }

    /// Screen node: Metal Surface Output colour space identifier.
    var selectedMetalColorSpace: String = "extendedLinearDisplayP3"

    var configDescriptionText: String? { ocioConfig?.configDescription() }
    private(set) var configDisplayPath: String = ""
    private(set) var isUsingBundledConfig: Bool = true

    var selectedLayer: String = "" {
        didSet {
            if isResettingLayer { return }
            if selectedLayer != oldValue, let seq = sequenceSource {
                seq.selectedLayer = selectedLayer
            } else if selectedLayer != oldValue, let url = currentFileURL {
                Task { await loadImage(from: url, layer: selectedLayer) }
            }
        }
    }

    /// True while a newly opened still puts `selectedLayer` back to the default,
    /// so that the reset does not load the file a second time.
    @ObservationIgnored private var isResettingLayer = false

    var exposure: Float = 0.0 {
        didSet { renderRevision &+= 1 }
    }

    var channel: IOSViewChannel = .rgb {
        didSet { renderRevision &+= 1 }
    }

    private(set) var sourceTexture: MTLTexture?
    private(set) var imageInfo: IOSImageInfo?
    private(set) var currentFileURL: URL?
    private(set) var isLoading: Bool = false
    private(set) var isPipelineReady: Bool = false
    private(set) var statusError: String?
    private(set) var renderRevision: UInt64 = 0
    /// Incremented whenever the OCIO GPU pipeline is rebuilt.
    private(set) var pipelineRevision: UInt64 = 0
    /// EXIF orientation (1...8) of the current still; 1 = upright.
    private(set) var imageOrientation: Int = 1

    /// The currently open movie (AVFoundation), nil for stills.
    private(set) var movieSource: MovieSource?
    /// Security-scoped URL kept open while a movie streams from Files / iCloud Drive.
    private var movieScopedURL: URL?
    private var movieGeneration = 0

    /// The currently open image sequence, nil otherwise.
    private(set) var sequenceSource: ImageSequenceSource?
    /// Security-scoped URLs kept open while a sequence (or its folder) is open.
    private var sequenceScopedURLs: [URL] = []
    private var sequenceGeneration = 0
    /// Folder granted via Open Folder, kept accessible (security scope) while active.
    private(set) var activeFolderURL: URL?
    private var activeFolderScoped = false
    /// True while the exposure slider is being dragged (preview-resolution OCIO).
    var isExposureScrubbing: Bool = false {
        didSet { if isExposureScrubbing != oldValue { renderRevision &+= 1 } }
    }

    var currentEDRHeadroom: CGFloat = 1.0
    var potentialEDRHeadroom: CGFloat = 1.0

    var metalSurfaceIdentifier: String { selectedMetalColorSpace }

    private(set) var maxLuminance: Float = 0

    var hasSampleEXR: Bool {
        sampleEXRURL != nil
    }

    private var sampleEXRURL: URL? {
        Bundle.main.url(forResource: "OCIO_logo_frame_flared", withExtension: "exr", subdirectory: "SampleImages")
            ?? Bundle.main.url(forResource: "OCIO_logo_frame_flared", withExtension: "exr")
    }

    private var tempPhotoURL: URL?

    init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.gpuProcessor = dev.map { OCIOGPUProcessor(device: $0) }
        updateEDRHeadroom()
        loadBundledOCIOConfig()
    }

    func updateEDRHeadroom(screen: UIScreen? = nil) {
        let targetScreen = screen ?? activeScreen()
        // Only write on change: this runs from updateUIView, and assigning an
        // observed property invalidates SwiftUI, which would loop forever.
        let current = targetScreen?.currentEDRHeadroom ?? 1.0
        let potential = targetScreen?.potentialEDRHeadroom ?? 1.0
        if current != currentEDRHeadroom { currentEDRHeadroom = current }
        if potential != potentialEDRHeadroom { potentialEDRHeadroom = potential }
        // Desktop EDR poll: rebuild dynamic ACES2 only when auto nits is on and the
        // headroom moved by more than 1% relative to the value used last time.
        if dynamicACES2Mode && dynamicACES2AutoNits && sourceTexture != nil {
            let c = Float(current)
            if abs(c - lastACES2EDR) / max(lastACES2EDR, 1e-6) > 0.01 {
                lastACES2EDR = c
                rebuildPipeline()
            }
        }
    }

    private func activeScreen() -> UIScreen? {
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                return windowScene.screen
            }
        }
        return nil
    }

    private func loadBundledOCIOConfig() {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "studio-config-v4.0.0_aces-v2.0_ocio-v2.5", withExtension: "ocio", subdirectory: "OCIO"),
            Bundle.main.url(forResource: "studio-config-v4.0.0_aces-v2.0_ocio-v2.5", withExtension: "ocio")
        ]
        for candidate in candidates.compactMap({ $0 }) {
            do {
                let cfg = try OCIOConfig(path: candidate.path)
                applyConfig(cfg, name: candidate.lastPathComponent)
                configDisplayPath = "Built-in: \(candidate.lastPathComponent)"
                isUsingBundledConfig = true
                return
            } catch {
                statusError = "OCIO config load failed: \(error.localizedDescription)"
            }
        }
        if let raw = OCIOConfig.rawConfig() {
            applyConfig(raw, name: "Raw (built-in)")
            configDisplayPath = "Built-in: Raw"
            isUsingBundledConfig = true
        }
    }

    private func applyConfig(_ cfg: OCIOConfig, name: String) {
        ocioConfig = cfg
        ocioConfigName = name
        availableColorSpaces = cfg.colorSpaceNames()
        availableDisplays = cfg.displayNames()

        // Desktop initialisePipeline: default display/view from the OCIO config.
        let defaultDisplay = cfg.defaultDisplay()
        let preferredDisplay = defaultDisplay.isEmpty ? (availableDisplays.first ?? "") : defaultDisplay

        selectedDisplay = preferredDisplay
        refreshViewsForDisplay()

        if let linear = cfg.sceneLinearColorSpace(), availableColorSpaces.contains(linear) {
            selectedInputSpace = linear
        } else if let first = availableColorSpaces.first {
            selectedInputSpace = first
        }
        selectedWorkingSpace = selectedInputSpace
        selectedMetalColorSpace = dynamicACES2Mode ? "extendedDisplayP3" : DisplaySurfaceMapping.shared.surface(forDisplay: selectedDisplay)
    }

    /// Family tree built from OCIO family paths ("Input/ARRI"), same as desktop.
    func colorSpaceFamilyTree() -> IOSColorSpaceFamilyNode {
        let root = IOSColorSpaceFamilyNode(name: "Root")
        guard let cfg = ocioConfig else { return root }
        for name in availableColorSpaces {
            let fam = cfg.family(forColorSpace: name)
            let segs = fam.isEmpty ? [] : fam.split(separator: "/").map(String.init)
            root.insert(colorSpace: name, path: segs)
        }
        return root
    }

    func views(forDisplay display: String) -> [String] {
        ocioConfig?.viewNames(forDisplay: display) ?? []
    }

    /// Load a user-chosen OCIO config (desktop Config node folder button).
    func loadConfig(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OCIOConfigs", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: dst) }
            try FileManager.default.copyItem(at: url, to: dst)
            let cfg = try OCIOConfig(path: dst.path)
            applyConfig(cfg, name: dst.lastPathComponent)
            configDisplayPath = dst.path
            isUsingBundledConfig = false
            statusError = nil
            rebuildPipeline()
        } catch {
            statusError = "OCIO config load failed: \(error.localizedDescription)"
        }
    }

    func revertToBuiltInConfig() {
        loadBundledOCIOConfig()
        rebuildPipeline()
    }

    private func refreshViewsForDisplay() {
        guard let cfg = ocioConfig, !selectedDisplay.isEmpty else {
            availableViews = []
            selectedView = ""
            return
        }
        let views = cfg.viewNames(forDisplay: selectedDisplay)
        availableViews = views
        if !views.contains(selectedView) {
            let defaultView = cfg.defaultView(forDisplay: selectedDisplay)
            let preferredView = defaultView.isEmpty ? (views.first ?? "") : defaultView
            selectedView = preferredView
        }
    }

    func loadSampleEXR() async {
        guard let url = sampleEXRURL else { return }
        await loadImage(from: url)
    }

    func loadImageData(_ data: Data, suggestedExtension: String, displayName: String) async {
        let ext = suggestedExtension.isEmpty ? "heic" : suggestedExtension
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tristimulator-photo-\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url, options: .atomic)
            if let old = tempPhotoURL {
                try? FileManager.default.removeItem(at: old)
            }
            tempPhotoURL = url
            await loadImage(from: url, displayNameOverride: displayName)
        } catch {
            statusError = "Could not open photo: \(error.localizedDescription)"
        }
    }

    func loadImage(from url: URL, layer: String = "", displayNameOverride: String? = nil) async {
        guard let device else {
            statusError = "Metal device unavailable"
            return
        }
        isLoading = true
        statusError = nil
        defer { isLoading = false }

        let didStartAccess = url.startAccessingSecurityScopedResource()
        var keepAccessForMovie = false
        defer {
            if didStartAccess && !keepAccessForMovie {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if MovieSource.isMovieFile(url) {
            keepAccessForMovie = await loadMovie(from: url, didStartAccess: didStartAccess,
                                                 displayNameOverride: displayNameOverride)
            return
        }
        closeMovie()
        closeSequence()

        let path = url.path
        let ext = url.pathExtension.lowercased()
        let isEXR = (ext == "exr" || ext == "sxr")

        do {
            let loaded: (MTLTexture, OIIOImageSpec, [String]) = try await Task.detached(priority: .userInitiated) {
                if isEXR {
                    let spec = try OpenImageIOBridge.readMetadata(atPath: path)
                    let layers = (try? OpenImageIOBridge.layerNames(atPath: path)) ?? spec.layerNames
                    let tex = try OpenImageIOBridge.readTexture(atPath: path, layer: layer, device: device)
                    return (tex, spec, layers)
                } else {
                    // Direct-to-texture decode (ImageIO for JPEG/PNG/HEIC/TIFF,
                    // OIIO otherwise) without keeping a second CPU copy.
                    let spec = try OpenImageIOBridge.readMetadata(atPath: path)
                    let tex = try OpenImageIOBridge.readTexture(atPath: path, layer: layer, device: device)
                    return (tex, spec, spec.layerNames)
                }
            }.value

            sourceTexture = loaded.0
            imageOrientation = Self.orientation(from: loaded.1, path: path)
            maxLuminance = loaded.1.maxLuminance
            currentFileURL = url
            let spec = loaded.1
            imageInfo = IOSImageInfo(
                filename: displayNameOverride ?? url.lastPathComponent,
                fileURL: url,
                width: (5...8).contains(imageOrientation) ? Int(spec.height) : Int(spec.width),
                height: (5...8).contains(imageOrientation) ? Int(spec.width) : Int(spec.height),
                channels: Int(spec.channels),
                bitDepth: Int(spec.bitDepth),
                detectedColorSpace: spec.colorSpace,
                isHDR: spec.isHDR,
                layerNames: loaded.2,
                attributes: spec.attributes
            )
            exposure = 0.0
            channel = .rgb

            if layer.isEmpty {
                // The previous file's layer name does not apply to this one.
                isResettingLayer = true
                selectedLayer = ""
                isResettingLayer = false
                autoSelectInputColorSpace(for: url, spec: spec)
            }
            rebuildPipeline()
            renderRevision &+= 1
        } catch {
            statusError = error.localizedDescription
        }
    }

    private func autoSelectInputColorSpace(for url: URL, spec: OIIOImageSpec) {
        guard let cfg = ocioConfig else { return }
        if let ruleSpace = cfg.colorSpaceFromFileRules(forPath: url.path),
           availableColorSpaces.contains(ruleSpace),
           !ruleSpace.isEmpty {
            selectedInputSpace = ruleSpace
            return
        }
        let ext = url.pathExtension.lowercased()
        if ext == "exr" || ext == "hdr" || ext == "sxr" {
            if let linear = cfg.sceneLinearColorSpace(), availableColorSpaces.contains(linear) {
                selectedInputSpace = linear
                return
            }
        }
        let tag = spec.colorSpace.lowercased()
        if tag.contains("p3") {
            if let match = availableColorSpaces.first(where: { $0.localizedCaseInsensitiveContains("display p3") && !$0.localizedCaseInsensitiveContains("linear") }) {
                selectedInputSpace = match
                return
            }
        }
        if let srgb = availableColorSpaces.first(where: { $0.localizedCaseInsensitiveContains("srgb") && $0.localizedCaseInsensitiveContains("texture") })
            ?? availableColorSpaces.first(where: { $0.localizedCaseInsensitiveContains("srgb") }) {
            selectedInputSpace = srgb
        }
    }

    func rebuildPipelinePublic() { rebuildPipeline() }

    /// True while a pipeline build is running.
    @ObservationIgnored private var isBuildingPipeline = false
    /// A setting changed during the running build, so build again when it ends.
    @ObservationIgnored private var needsPipelineRebuild = false

    /// Build the OCIO pipeline for the current settings.
    ///
    /// One build runs at a time. Builds started side by side can finish out of order,
    /// which would leave the image rendered with settings the UI no longer shows.
    func rebuildPipeline() {
        if isBuildingPipeline {
            needsPipelineRebuild = true
            return
        }
        guard let cfg = ocioConfig,
              let gpu = gpuProcessor,
              !selectedInputSpace.isEmpty else {
            return
        }
        let useACES2 = dynamicACES2Mode
        let useInverse = sourceInverseDisplayMode && !sourceInverseDisplay.isEmpty && !sourceInverseView.isEmpty
        if !useACES2 && (selectedDisplay.isEmpty || selectedView.isEmpty) { return }

        let src = selectedInputSpace
        let disp = selectedDisplay
        let view = selectedView
        let invDisplay = sourceInverseDisplay
        let invView = sourceInverseView
        let gamut = dynamicACES2Gamut
        // Integer nits only: OCIO's ACES 2 BuiltinTransform rejects fractional peak_luminance.
        let peak: Float = effectiveACES2PeakNits
        if useACES2 && dynamicACES2AutoNits { lastACES2EDR = Float(currentEDRHeadroom) }

        isBuildingPipeline = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if useACES2 {
                    guard let linear = cfg.sceneLinearColorSpace() else {
                        throw NSError(domain: "TristimulatoriOS", code: -2, userInfo: [NSLocalizedDescriptionKey: "Config has no scene-linear colour space"])
                    }
                    let proc = try OCIOProcessor.makeDynamicACES2Processor(
                        config: cfg, sourceSpace: linear, peakNits: Double(peak), outputGamutXY: gamut.xy)
                    if useInverse {
                        try gpu.setupCombinedInverseDisplayACES2Transform(
                            config: cfg, inverseDisplay: invDisplay, inverseView: invView,
                            peakNits: peak, gamutTag: gamut.rawValue, aces2Processor: proc)
                    } else {
                        try gpu.setupCombinedACES2Transform(
                            config: cfg, sourceSpace: src, peakNits: peak,
                            gamutTag: gamut.rawValue, aces2Processor: proc)
                    }
                } else if useInverse {
                    try gpu.setupCombinedInverseDisplayTransform(
                        config: cfg, inverseDisplay: invDisplay, inverseView: invView,
                        display: disp, view: view)
                } else {
                    try gpu.setupCombinedTransform(
                        config: cfg, sourceSpace: src, display: disp, view: view)
                }
                await MainActor.run {
                    self?.isPipelineReady = true
                    self?.pipelineRevision &+= 1
                    self?.statusError = nil
                    if useACES2 { self?.dynamicACES2PeakNits = peak }
                    self?.renderRevision &+= 1
                    self?.pipelineBuildEnded()
                }
            } catch {
                await MainActor.run {
                    self?.isPipelineReady = false
                    self?.statusError = "OCIO pipeline error: \(error.localizedDescription)"
                    self?.pipelineBuildEnded()
                }
            }
        }
    }

    private func pipelineBuildEnded() {
        isBuildingPipeline = false
        if needsPipelineRebuild {
            needsPipelineRebuild = false
            rebuildPipeline()
        }
    }
}

extension IOSImageEngine {
    /// Reads EXIF/TIFF Orientation (1...8) from ImageIO metadata
    /// ("ImageIO.Orientation") or the OIIO "Orientation" attribute.
    static func orientation(from spec: OIIOImageSpec, path: String) -> Int {
        let attrs = spec.attributes
        for key in ["ImageIO.Orientation", "Orientation", "Exif.Image.Orientation"] {
            if let raw = attrs[key] {
                let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if let v = Int(digits), (1...8).contains(v) { return v }
            }
        }
        // Fallback: ask ImageIO directly (covers formats whose metadata bridge
        // doesn't surface the tag, e.g. DNG).
        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let v = props[kCGImagePropertyOrientation] as? Int, (1...8).contains(v) {
            return v
        }
        return 1
    }

    // MARK: - Image sequences (shared ImageSequenceSource)

    func closeSequence() {
        guard sequenceSource != nil || !sequenceScopedURLs.isEmpty else { return }
        sequenceGeneration &+= 1
        sequenceSource?.pause()
        sequenceSource?.onFrame = nil
        sequenceSource = nil
        for u in sequenceScopedURLs { u.stopAccessingSecurityScopedResource() }
        sequenceScopedURLs = []
    }

    /// Take ownership of already-started security scopes (released on close).
    func holdSequenceScopes(_ urls: [URL]) {
        sequenceScopedURLs.append(contentsOf: urls)
    }

    /// Open a sequence. A representative frame discovers siblings in its folder;
    /// explicitFrames (multi-selection) is used instead when provided.
    func loadSequence(representative: URL?, explicitFrames: [URL] = [],
                      heldScopedURLs: [URL] = [], label: String? = nil) async {
        guard let device else { return }
        isLoading = true
        statusError = nil
        defer { isLoading = false }
        closeMovie()
        closeSequence()
        sequenceGeneration &+= 1
        let generation = sequenceGeneration
        sequenceScopedURLs = heldScopedURLs

        let seq: ImageSequenceSource
        if !explicitFrames.isEmpty {
            seq = ImageSequenceSource(frameURLs: explicitFrames, device: device)
        } else if let representative {
            seq = ImageSequenceSource(representativeURL: representative, device: device)
        } else {
            return
        }
        sequenceSource = seq

        var firstData: ImageData?
        seq.onFrame = { [weak self] tex, data in
            guard let self, self.sequenceGeneration == generation, self.sequenceSource === seq else { return }
            let isFirst = firstData == nil
            if isFirst { firstData = data }
            self.sourceTexture = tex
            if !data.metadata.layerNames.isEmpty, let info = self.imageInfo, info.layerNames != data.metadata.layerNames {
                self.imageInfo = IOSImageInfo(filename: info.filename, fileURL: info.fileURL, width: info.width, height: info.height,
                                    channels: info.channels, bitDepth: info.bitDepth, detectedColorSpace: info.detectedColorSpace,
                                    isHDR: info.isHDR, layerNames: data.metadata.layerNames, attributes: info.attributes)
            }
            self.renderRevision &+= 1
        }
        await seq.loadMetadata()
        guard generation == sequenceGeneration else { return }
        guard seq.isLoaded, let tex = sourceTexture else {
            statusError = "Could not decode the first frame of the sequence"
            closeSequence()
            return
        }
        let firstURL = seq.frames.first ?? representative ?? explicitFrames[0]
        imageOrientation = 1
        currentFileURL = firstURL
        let meta = firstData?.metadata
        let w = firstData?.width ?? tex.width
        let h = firstData?.height ?? tex.height
        imageInfo = IOSImageInfo(
            filename: label ?? Self.sequenceDisplayName(seq),
            fileURL: firstURL,
            width: w,
            height: h,
            channels: firstData?.channels ?? 4,
            bitDepth: meta?.bitDepth ?? 16,
            detectedColorSpace: meta?.colorSpace ?? "",
            isHDR: meta?.isHDR ?? false,
            layerNames: meta?.layerNames ?? [],
            attributes: meta?.attributes ?? [:]
        )
        maxLuminance = meta?.maxLuminance ?? 0
        exposure = 0.0
        channel = .rgb
        selectedLayer = ""
        // Same auto-detection as stills (OCIO file rules, EXR scene-linear, tags).
        autoSelectInputColorSpaceForSequence(url: firstURL, colorSpaceTag: meta?.colorSpace ?? "")
        rebuildPipeline()
        renderRevision &+= 1
    }

    private func autoSelectInputColorSpaceForSequence(url: URL, colorSpaceTag: String) {
        guard let cfg = ocioConfig else { return }
        if let ruleSpace = cfg.colorSpaceFromFileRules(forPath: url.path),
           availableColorSpaces.contains(ruleSpace), !ruleSpace.isEmpty {
            selectedInputSpace = ruleSpace
            return
        }
        let ext = url.pathExtension.lowercased()
        if ext == "exr" || ext == "hdr" || ext == "sxr" {
            if let linear = cfg.sceneLinearColorSpace(), availableColorSpaces.contains(linear) {
                selectedInputSpace = linear
                return
            }
        }
        let tag = colorSpaceTag.lowercased()
        if tag.contains("p3") {
            if let match = availableColorSpaces.first(where: { $0.localizedCaseInsensitiveContains("display p3") && !$0.localizedCaseInsensitiveContains("linear") }) {
                selectedInputSpace = match
                return
            }
        }
        if let srgb = availableColorSpaces.first(where: { $0.localizedCaseInsensitiveContains("srgb") && $0.localizedCaseInsensitiveContains("texture") })
            ?? availableColorSpaces.first(where: { $0.localizedCaseInsensitiveContains("srgb") }) {
            selectedInputSpace = srgb
        }
    }

    /// Collapsed clip name for the loaded sequence, e.g. beauty.[0001-0120].exr
    static func sequenceDisplayName(_ seq: ImageSequenceSource) -> String {
        guard let first = seq.frames.first else { return "Sequence" }
        let ext = first.pathExtension
        let stem = first.deletingPathExtension().lastPathComponent
        let digits = String(stem.reversed().prefix(while: { $0.isNumber }).reversed())
        let prefix = String(stem.dropLast(digits.count))
        guard let lo = seq.frameNumbers.first, let hi = seq.frameNumbers.last, seq.frames.count > 1 else {
            return first.lastPathComponent
        }
        let width = digits.count
        return "\(prefix)[\(String(format: "%0\(width)d", lo))\u{2013}\(String(format: "%0\(width)d", hi))].\(ext)"
    }

    func sequenceTogglePlay() {
        guard let s = sequenceSource else { return }
        if s.isPlaying { s.pause() } else { s.play() }
    }

    func sequenceStep(_ forward: Bool) {
        guard let s = sequenceSource else { return }
        s.pause()
        Task { @MainActor in
            if forward { await s.stepForward() } else { await s.stepBackward() }
        }
    }

    // MARK: - Movies (AVFoundation via shared MovieSource)

    /// Stop and release any open movie, including its security-scoped access.
    func closeMovie() {
        guard movieSource != nil || movieScopedURL != nil else { return }
        movieGeneration &+= 1
        movieSource?.pause()
        movieSource?.stopFrameExtraction()
        movieSource?.onFrame = nil
        movieSource = nil
        if let scoped = movieScopedURL {
            scoped.stopAccessingSecurityScopedResource()
            movieScopedURL = nil
        }
    }

    /// Returns true when the security scope must stay open (movie opened).
    private func loadMovie(from url: URL, didStartAccess: Bool, displayNameOverride: String?) async -> Bool {
        guard let device else { return false }
        closeMovie()
        closeSequence()
        movieGeneration &+= 1
        let generation = movieGeneration

        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Audio session failures shouldn't block video playback.
        }

        let movie = MovieSource(url: url, device: device)
        await movie.loadMetadata()
        guard generation == movieGeneration else { return false }
        guard movie.isLoaded else {
            statusError = "Could not open movie \(url.lastPathComponent)"
            return false
        }

        // Rotation from the video track's preferredTransform.
        var orientation = 1
        if let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
           let t = try? await track.load(.preferredTransform) {
            orientation = Self.orientation(fromPreferredTransform: t)
        }

        guard let first = await movie.seekAndCapture(to: 0) else {
            statusError = "Could not decode the first frame of \(url.lastPathComponent)"
            return false
        }
        guard generation == movieGeneration else { return false }

        if didStartAccess { movieScopedURL = url }
        movieSource = movie

        // Starting source space: NCLC/colr tags, then OCIO file rules, then Rec.709.
        var fileRule: String? = nil
        if let cfg = ocioConfig, let rule = cfg.colorSpaceFromFileRules(forPath: url.path), !rule.isEmpty {
            fileRule = rule
        }
        if let resolved = MovieColorSpaceDefault.resolve(
            tags: movie.colorTags,
            fileRuleSpace: fileRule,
            availableSpaces: availableColorSpaces
        ) {
            movie.defaultSourceSpace = resolved
        }
        selectedInputSpace = movie.defaultSourceSpace

        imageOrientation = orientation
        sourceTexture = first
        maxLuminance = 0
        currentFileURL = url
        let swap = (5...8).contains(orientation)
        let bits: Int
        switch first.pixelFormat {
        case .rgba32Float: bits = 32
        case .rgba16Unorm, .rgba16Float: bits = 16
        default: bits = 8
        }
        imageInfo = IOSImageInfo(
            filename: displayNameOverride ?? url.lastPathComponent,
            fileURL: url,
            width: swap ? first.height : first.width,
            height: swap ? first.width : first.height,
            channels: 3,
            bitDepth: bits,
            detectedColorSpace: movie.defaultSourceSpace,
            isHDR: false,
            layerNames: [],
            attributes: [:]
        )
        exposure = 0.0
        channel = .rgb
        rebuildPipeline()
        renderRevision &+= 1

        movie.onFrame = { [weak self] tex, _ in
            guard let self, self.movieGeneration == generation, self.movieSource === movie else { return }
            self.sourceTexture = tex
            self.renderRevision &+= 1
        }
        movie.startFrameExtraction()
        return didStartAccess
    }

    /// Maps a video track's preferredTransform to an EXIF-style orientation (1...8).
    static func orientation(fromPreferredTransform t: CGAffineTransform) -> Int {
        let epsilon = 0.01
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < epsilon }
        if near(t.a, 1) && near(t.d, 1) { return 1 }                 // identity
        if near(t.a, -1) && near(t.d, -1) { return 3 }               // 180
        if near(t.b, 1) && near(t.c, -1) { return 6 }                // 90 CW
        if near(t.b, -1) && near(t.c, 1) { return 8 }                // 90 CCW
        if near(t.a, -1) && near(t.d, 1) { return 2 }                // mirrored
        if near(t.a, 1) && near(t.d, -1) { return 4 }                // mirrored vertical
        if near(t.b, 1) && near(t.c, 1) { return 5 }                 // transpose
        if near(t.b, -1) && near(t.c, -1) { return 7 }               // transverse
        return 1
    }

    // Transport helpers
    func movieTogglePlay() {
        guard let m = movieSource else { return }
        if m.isPlaying { m.pause() } else { m.play() }
    }

    func movieStep(_ forward: Bool) {
        guard let m = movieSource else { return }
        m.pause()
        Task { @MainActor in
            let tex = forward ? await m.stepForward() : await m.stepBackward()
            if let tex, self.movieSource === m {
                self.sourceTexture = tex
                self.renderRevision &+= 1
            }
        }
    }

    // MARK: - Folder browsing

    /// Adopt a folder picked in Files. Returns true if a single sequence was auto-opened.
    func openFolder(_ folder: URL) async -> Bool {
        releaseActiveFolder()
        activeFolderScoped = folder.startAccessingSecurityScopedResource()
        activeFolderURL = folder
        let listing = IOSFolderScanner.scan(folder)
        if listing.subfolderCount == 0 && listing.clipCount == 1, let seq = listing.sequences.first {
            await openFolderSequence(seq)
            return true
        }
        return false
    }

    func releaseActiveFolder() {
        if let f = activeFolderURL, activeFolderScoped { f.stopAccessingSecurityScopedResource() }
        activeFolderURL = nil
        activeFolderScoped = false
    }

    /// Open a collapsed sequence from the active folder (folder scope covers its frames).
    func openFolderSequence(_ seq: IOSFolderSequence) async {
        await loadSequence(representative: nil, explicitFrames: seq.frames, label: seq.name)
    }

    /// Multi-selection from Open File: 1 item opens normally; 2+ images become a sequence.
    func openSelection(_ urls: [URL]) async {
        releaseActiveFolder()
        guard urls.count > 1 else {
            if let u = urls.first { await loadImage(from: u) }
            return
        }
        let images = urls.filter { !$0.hasDirectoryPath && !MovieSource.isMovieFile($0) }
        guard images.count >= 2 else {
            if let u = urls.first { await loadImage(from: u) }
            return
        }
        var held: [URL] = []
        for u in images where u.startAccessingSecurityScopedResource() { held.append(u) }
        let sorted = images.sorted { ImageSequenceSource.frameNumberOf($0) < ImageSequenceSource.frameNumberOf($1) }
        await loadSequence(representative: nil, explicitFrames: sorted, heldScopedURLs: held)
    }

}

/// Mirrors desktop ACES2Gamut (ImageManager.swift) without pulling in AppKit.
enum IOSACES2Gamut: String, CaseIterable, Identifiable {
    case rec709  = "Rec.709"
    case p3d65   = "P3-D65"
    case rec2020 = "Rec.2020"
    var id: String { rawValue }
    var xy: [Double] {
        switch self {
        case .p3d65:   return [0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290]
        case .rec709:  return [0.640, 0.330, 0.300, 0.600, 0.150, 0.060, 0.3127, 0.3290]
        case .rec2020: return [0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290]
        }
    }
    var xyNumbers: [NSNumber] { xy.map { NSNumber(value: $0) } }
}

/// Mirrors desktop ColorSpaceFamilyNode (ImageManager.swift).
final class IOSColorSpaceFamilyNode: Identifiable {
    let id = UUID()
    let name: String
    var colorSpaces: [String] = []
    var children: [IOSColorSpaceFamilyNode] = []
    init(name: String) { self.name = name }
    func insert(colorSpace: String, path: [String]) {
        if path.isEmpty {
            colorSpaces.append(colorSpace)
        } else {
            let childName = path[0]
            let remaining = Array(path.dropFirst())
            if let existing = children.first(where: { $0.name == childName }) {
                existing.insert(colorSpace: colorSpace, path: remaining)
            } else {
                let child = IOSColorSpaceFamilyNode(name: childName)
                children.append(child)
                child.insert(colorSpace: colorSpace, path: remaining)
            }
        }
    }
}
