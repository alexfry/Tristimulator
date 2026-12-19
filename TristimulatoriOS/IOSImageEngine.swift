//
//  IOSImageEngine.swift
//  TristimulatoriOS
//

import Foundation
import Metal
import Observation
import simd
import UIKit

enum IOSViewChannel: String, CaseIterable, Identifiable {
    case rgb = "RGB"
    case red = "R"
    case green = "G"
    case blue = "B"
    case alpha = "A"
    case luma = "Y"

    var id: String { rawValue }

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

    var selectedLayer: String = "" {
        didSet {
            if selectedLayer != oldValue, let url = currentFileURL {
                Task { await loadImage(from: url, layer: selectedLayer) }
            }
        }
    }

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

    var currentEDRHeadroom: CGFloat = 1.0
    var potentialEDRHeadroom: CGFloat = 1.0

    var metalSurfaceIdentifier: String {
        DisplaySurfaceMapping.shared.surface(forDisplay: selectedDisplay)
    }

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
        currentEDRHeadroom = targetScreen?.currentEDRHeadroom ?? 1.0
        potentialEDRHeadroom = targetScreen?.potentialEDRHeadroom ?? 1.0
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
                return
            } catch {
                statusError = "OCIO config load failed: \(error.localizedDescription)"
            }
        }
        if let raw = OCIOConfig.rawConfig() {
            applyConfig(raw, name: "Raw (built-in)")
        }
    }

    private func applyConfig(_ cfg: OCIOConfig, name: String) {
        ocioConfig = cfg
        ocioConfigName = name
        availableColorSpaces = cfg.colorSpaceNames()
        availableDisplays = cfg.displayNames()

        // Prefer Display P3 HDR on iPhone XDR displays when present in the config.
        let preferredDisplay = availableDisplays.first(where: {
            $0.localizedCaseInsensitiveContains("display p3") && $0.localizedCaseInsensitiveContains("hdr")
        }) ?? availableDisplays.first(where: {
            $0.localizedCaseInsensitiveContains("display p3")
        }) ?? cfg.defaultDisplay()

        selectedDisplay = preferredDisplay
        refreshViewsForDisplay()

        if let linear = cfg.sceneLinearColorSpace(), availableColorSpaces.contains(linear) {
            selectedInputSpace = linear
        } else if let first = availableColorSpaces.first {
            selectedInputSpace = first
        }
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
            let preferredView = views.first(where: {
                $0.localizedCaseInsensitiveContains("aces 2.0") && $0.localizedCaseInsensitiveContains("1000")
            }) ?? views.first(where: {
                $0.localizedCaseInsensitiveContains("aces 2.0")
            }) ?? cfg.defaultView(forDisplay: selectedDisplay)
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
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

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
                    let img = try OpenImageIOBridge.readImage(atPath: path)
                    guard let tex = img.createMetalTexture(device) else {
                        throw NSError(domain: "TristimulatoriOS", code: -1, userInfo: [
                            NSLocalizedDescriptionKey: "Failed to upload image to Metal texture"
                        ])
                    }
                    return (tex, img.spec, img.spec.layerNames)
                }
            }.value

            sourceTexture = loaded.0
            currentFileURL = url
            let spec = loaded.1
            imageInfo = IOSImageInfo(
                filename: displayNameOverride ?? url.lastPathComponent,
                fileURL: url,
                width: Int(spec.width),
                height: Int(spec.height),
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

    func rebuildPipeline() {
        guard let cfg = ocioConfig,
              let gpu = gpuProcessor,
              !selectedInputSpace.isEmpty,
              !selectedDisplay.isEmpty,
              !selectedView.isEmpty else {
            return
        }

        let src = selectedInputSpace
        let disp = selectedDisplay
        let view = selectedView

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try gpu.setupCombinedTransform(
                    config: cfg,
                    sourceSpace: src,
                    display: disp,
                    view: view
                )
                await MainActor.run {
                    self?.isPipelineReady = true
                    self?.statusError = nil
                    self?.renderRevision &+= 1
                }
            } catch {
                await MainActor.run {
                    self?.isPipelineReady = false
                    self?.statusError = "OCIO pipeline error: \(error.localizedDescription)"
                }
            }
        }
    }
}
