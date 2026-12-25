//
//  IOSImageEngineTests.swift
//  TristimulatoriOSTests
//

import Testing
import CoreGraphics
import Foundation
@testable import Tristimulator

@Suite("Image engine", .serialized)
@MainActor
struct IOSImageEngineTests {

    /// Poll until `condition` holds. Shader compiles on a CI simulator can be slow.
    private func waitUntil(timeout: Duration = .seconds(90), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    // MARK: Values

    @Test func movieRotationMapsToEXIFOrientation() {
        func orientation(_ t: CGAffineTransform) -> Int { IOSImageEngine.orientation(fromPreferredTransform: t) }
        #expect(orientation(.identity) == 1)
        #expect(orientation(CGAffineTransform(rotationAngle: .pi)) == 3)
        #expect(orientation(CGAffineTransform(rotationAngle: .pi / 2)) == 6)
        #expect(orientation(CGAffineTransform(rotationAngle: -.pi / 2)) == 8)
        // Portrait phone video: a rotation plus a translation back into frame.
        #expect(orientation(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)) == 6)
    }

    @Test func peakNitsIsAWholeNumberInRange() {
        // OCIO's ACES 2 transform rejects a fractional peak luminance.
        let engine = IOSImageEngine()
        engine.dynamicACES2AutoNits = true
        engine.currentEDRHeadroom = 4.126
        #expect(engine.effectiveACES2PeakNits == 413)
        engine.currentEDRHeadroom = 0.5
        #expect(engine.effectiveACES2PeakNits == 100)

        engine.dynamicACES2AutoNits = false
        engine.dynamicACES2TargetNits = 523.4
        #expect(engine.effectiveACES2PeakNits == 523)
        engine.dynamicACES2TargetNits = 20
        #expect(engine.effectiveACES2PeakNits == 100)
        engine.dynamicACES2TargetNits = 20_000
        #expect(engine.effectiveACES2PeakNits == 10_000)
    }

    // MARK: Opening files

    @Test func opensTheSampleEXRWithTheBuiltInConfig() async throws {
        let engine = IOSImageEngine()
        #expect(engine.isUsingBundledConfig)
        #expect(engine.ocioConfigName == "studio-config-v4.0.0_aces-v2.0_ocio-v2.5.ocio")
        try #require(engine.hasSampleEXR)

        // A layer name left over from an earlier file must not carry over.
        engine.selectedLayer = "depth"
        await engine.loadSampleEXR()

        let texture = try #require(engine.sourceTexture)
        let info = try #require(engine.imageInfo)
        #expect(info.width == texture.width)
        #expect(info.height == texture.height)
        #expect(engine.selectedLayer == "")
        #expect(engine.selectedInputSpace == "ACES2065-1")
        #expect(await waitUntil { engine.isPipelineReady })
        #expect(engine.statusError == nil)
    }

    @Test func selectingSeveralFramesOpensASequence() async throws {
        let sample = try #require(Bundle.main.url(forResource: "OCIO_logo_frame_flared", withExtension: "exr"))
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("IOSImageEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = ["shot.0010.exr", "shot.0008.exr", "shot.0009.exr"].map { folder.appendingPathComponent($0) }
        for url in frames { try FileManager.default.copyItem(at: sample, to: url) }

        let engine = IOSImageEngine()
        await engine.openSelection(frames)

        let sequence = try #require(engine.sequenceSource)
        #expect(sequence.frameNumbers == [8, 9, 10])
        #expect(engine.imageInfo?.filename == "shot.[0008\u{2013}0010].exr")
        engine.closeSequence()
        #expect(engine.sequenceSource == nil)
    }

    // MARK: Pipeline

    @Test func rapidChangesEndOnTheLastSetting() async throws {
        let engine = IOSImageEngine()
        let gpu = try #require(engine.gpuProcessor)
        engine.dynamicACES2AutoNits = false
        for nits: Float in [300, 1000, 600, 450] {
            engine.dynamicACES2TargetNits = nits
            engine.rebuildPipeline()
        }
        func isOnLastSetting() -> Bool {
            engine.dynamicACES2PeakNits == 450
                && gpu.isACES2PipelineReady(sourceSpace: engine.selectedInputSpace, peakNits: 450,
                                            gamutTag: engine.dynamicACES2Gamut.rawValue)
        }
        #expect(await waitUntil { isOnLastSetting() })
        // No slower, older build may land afterwards.
        try await Task.sleep(for: .seconds(2))
        #expect(isOnLastSetting())
        #expect(engine.statusError == nil)
    }
}
