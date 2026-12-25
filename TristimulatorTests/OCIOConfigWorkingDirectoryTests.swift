//
//  OCIOConfigWorkingDirectoryTests.swift
//  TristimulatorTests
//
//  Loading an OCIO config must leave the process's current directory alone,
//  and LUTs referenced by relative path must still be found.
//

import Testing
import Foundation
@testable import Tristimulator

@Suite("OCIO config working directory")
struct OCIOConfigWorkingDirectoryTests {

    /// How a config refers to its LUT, and where the LUT sits relative to the config.
    struct Layout: Sendable {
        var searchPath: String?
        var lutSource: String
        var lutLocation: String
    }

    static let layouts = [
        Layout(searchPath: "luts", lutSource: "half.spi1d", lutLocation: "luts/half.spi1d"),
        Layout(searchPath: "../shared", lutSource: "half.spi1d", lutLocation: "../shared/half.spi1d"),
        Layout(searchPath: nil, lutSource: "luts/half.spi1d", lutLocation: "luts/half.spi1d"),
        Layout(searchPath: nil, lutSource: "half.spi1d", lutLocation: "half.spi1d"),
    ]

    /// Writes a config whose "half" colour space is a 1D LUT that maps 1.0 to 0.5.
    /// Returns the temporary root (to delete) and the config's path.
    private func makeConfig(_ layout: Layout) throws -> (root: URL, configPath: String) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ocio-cwd-\(UUID().uuidString)")
        let configDir = root.appendingPathComponent("config")
        let lutURL = configDir.appendingPathComponent(layout.lutLocation).standardizedFileURL
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: lutURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try """
        Version 1
        From 0.0 1.0
        Length 2
        Components 1
        {
         0.0
         0.5
        }

        """.write(to: lutURL, atomically: true, encoding: .utf8)

        let searchLine = layout.searchPath.map { "search_path: \($0)\n" } ?? ""
        let config = """
        ocio_profile_version: 2
        \(searchLine)roles: {default: lin, scene_linear: lin}
        displays:
          d:
            - !<View> {name: v, colorspace: lin}
        colorspaces:
          - !<ColorSpace> {name: lin}
          - !<ColorSpace>
            name: half
            to_scene_reference: !<FileTransform> {src: \(layout.lutSource), interpolation: linear}

        """
        let configURL = configDir.appendingPathComponent("config.ocio")
        try config.write(to: configURL, atomically: true, encoding: .utf8)
        return (root, configURL.path)
    }

    @Test(arguments: layouts)
    func relativeLUTLoadsWithoutChangingDirectory(_ layout: Layout) throws {
        let before = FileManager.default.currentDirectoryPath
        let (root, configPath) = try makeConfig(layout)
        defer { try? FileManager.default.removeItem(at: root) }

        let config = try OCIOConfig(path: configPath)
        #expect(FileManager.default.currentDirectoryPath == before)

        let processor = try OCIOProcessor(config: config, sourceSpace: "half", destinationSpace: "lin")
        let pixel: [Float] = [1, 1, 1, 1]
        let output = try processor.processPixelData(pixel.withUnsafeBytes { Data($0) },
                                                    width: 1, height: 1, channels: 4)
        let result = output.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(abs(result[0] - 0.5) < 1e-4)
        #expect(FileManager.default.currentDirectoryPath == before)
    }

    @Test func failedLoadLeavesDirectoryAlone() {
        let before = FileManager.default.currentDirectoryPath
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-config.ocio").path
        #expect(throws: (any Error).self) { _ = try OCIOConfig(path: missing) }
        #expect(FileManager.default.currentDirectoryPath == before)
    }
}
