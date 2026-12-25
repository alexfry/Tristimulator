//
//  IOSFolderScannerTests.swift
//  TristimulatoriOSTests
//

import Testing
import Foundation
@testable import Tristimulator

@Suite("Folder scanner")
@MainActor
struct IOSFolderScannerTests {

    private func scan(files: [String], folders: [String] = []) throws -> IOSFolderListing {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("IOSFolderScannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in folders {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        for name in files {
            try Data().write(to: root.appendingPathComponent(name))
        }
        return IOSFolderScanner.scan(root)
    }

    /// Each entry as "kind name", in listing order.
    private func summary(_ listing: IOSFolderListing) -> [String] {
        listing.entries.map { entry in
            switch entry {
            case .folder(let url):       return "folder \(url.lastPathComponent)"
            case .sequence(let sequence): return "sequence \(sequence.name)"
            case .movie(let url):        return "movie \(url.lastPathComponent)"
            case .still(let url):        return "still \(url.lastPathComponent)"
            }
        }
    }

    @Test func numberedFramesCollapseIntoOneClip() throws {
        let listing = try scan(
            files: ["beauty.0003.exr", "beauty.0001.exr", "beauty.0002.exr",
                    "plate.0001.exr", "logo.png", "edit.mov", "notes.txt"],
            folders: ["renders"])
        #expect(summary(listing) == [
            "folder renders",
            "sequence beauty.[0001\u{2013}0003].exr",
            "movie edit.mov",
            "still logo.png",
            "still plate.0001.exr",      // one numbered file is not a sequence
        ])
        #expect(listing.subfolderCount == 1)
        #expect(listing.clipCount == 4)
    }

    @Test func unpaddedFramesSortByNumber() throws {
        let listing = try scan(files: ["f.10.exr", "f.9.exr", "f.100.exr"])
        let sequence = try #require(listing.sequences.first)
        #expect(sequence.frames.map(\.lastPathComponent) == ["f.9.exr", "f.10.exr", "f.100.exr"])
    }

    @Test func sameNameInTwoFormatsIsTwoClips() throws {
        let listing = try scan(files: ["a.01.exr", "a.02.exr", "a.01.dpx", "a.02.dpx"])
        #expect(Set(listing.sequences.map(\.ext)) == ["exr", "dpx"])
        #expect(listing.sequences.allSatisfy { $0.frames.count == 2 })
    }
}
