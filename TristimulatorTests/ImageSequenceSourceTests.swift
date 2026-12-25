//
//  ImageSequenceSourceTests.swift
//  TristimulatorTests
//
//  ImageSequenceSource is shared with the iOS app, which adds a second way to
//  create one (an explicit list of files) and its own cache sizes. These tests
//  cover both initialisers and check that the Mac decode path is unchanged.
//

import Testing
import Foundation
import Metal
@testable import Tristimulator

@Suite("Image sequence source")
@MainActor
struct ImageSequenceSourceTests {

    private static let hasMetal = MTLCreateSystemDefaultDevice() != nil

    private var sampleEXR: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // TristimulatorTests/
            .deletingLastPathComponent()      // repo root
            .appendingPathComponent("Tristimulator/SampleImages/OCIO_logo_frame_flared.exr")
    }

    private func withTemporaryFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageSequenceSourceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @Test(.enabled(if: hasMetal))
    func representativeFrameFindsOnlyItsOwnSequence() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        try await withTemporaryFolder { folder in
            for name in ["shot.100.exr", "shot.9.exr", "shot.10.exr",
                         "other.10.exr", "shot.10.dpx", "notes.exr"] {
                try Data().write(to: folder.appendingPathComponent(name))
            }
            let sequence = ImageSequenceSource(
                representativeURL: folder.appendingPathComponent("shot.10.exr"), device: device)
            #expect(sequence.frames.map(\.lastPathComponent) == ["shot.9.exr", "shot.10.exr", "shot.100.exr"])
            #expect(sequence.frameNumbers == [9, 10, 100])
            #expect(sequence.frameCount == 3)
        }
    }

    @Test(.enabled(if: hasMetal))
    func explicitFramesAreSortedAndNothingElseIsAdded() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        try await withTemporaryFolder { folder in
            let all = ["shot.0008.exr", "shot.0009.exr", "shot.0010.exr", "shot.0100.exr"]
                .map { folder.appendingPathComponent($0) }
            for url in all { try Data().write(to: url) }
            // 0009 is on disk but was not selected.
            let sequence = ImageSequenceSource(frameURLs: [all[3], all[0], all[2]], device: device)
            #expect(sequence.frames == [all[0], all[2], all[3]])
            #expect(sequence.frameNumbers == [8, 10, 100])
            #expect(sequence.frameCount == 3)
        }
    }

    @Test(.enabled(if: hasMetal))
    func decodesAndStepsThroughAnEXRSequence() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let sample = sampleEXR
        try #require(FileManager.default.fileExists(atPath: sample.path), "missing \(sample.path)")
        let spec = try OpenImageIOBridge.readMetadata(atPath: sample.path)

        try await withTemporaryFolder { folder in
            for number in 1...3 {
                try FileManager.default.copyItem(
                    at: sample, to: folder.appendingPathComponent("frame.000\(number).exr"))
            }
            let sequence = ImageSequenceSource(
                representativeURL: folder.appendingPathComponent("frame.0001.exr"), device: device)
            var textures: [MTLTexture] = []
            sequence.onFrame = { texture, _ in textures.append(texture) }

            await sequence.loadMetadata()
            #expect(sequence.isLoaded)
            await sequence.stepForward()
            #expect(sequence.currentIndex == 1)
            await sequence.stepBackward()
            #expect(sequence.currentIndex == 0)

            #expect(textures.count >= 3)
            let expectedStorage: MTLStorageMode = device.hasUnifiedMemory ? .shared : .managed
            for texture in textures {
                #expect(texture.width == Int(spec.width))
                #expect(texture.height == Int(spec.height))
                #expect(texture.storageMode == expectedStorage)
            }
        }
    }
}
