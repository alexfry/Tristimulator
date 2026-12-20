
//
//  IOSFolderBrowser.swift
//  TristimulatoriOS
//
//  Folder scanning that collapses numbered image sequences into single
//  VFX-style clip rows, plus the Liquid Glass folder browser sheet with
//  subfolder drill-down.
//

import SwiftUI

struct IOSFolderSequence: Identifiable, Hashable {
    let id: String
    /// Collapsed display name, e.g. "beauty.[0001–0120].exr".
    let name: String
    let frames: [URL]
    let ext: String
    var representative: URL { frames[0] }
}

enum IOSFolderEntry: Identifiable, Hashable {
    case folder(URL)
    case sequence(IOSFolderSequence)
    case movie(URL)
    case still(URL)

    var id: String {
        switch self {
        case .folder(let u): return "d:" + u.path
        case .sequence(let s): return "s:" + s.id
        case .movie(let u): return "m:" + u.path
        case .still(let u): return "i:" + u.path
        }
    }
}

struct IOSFolderListing {
    let folder: URL
    let entries: [IOSFolderEntry]
    var subfolderCount: Int { entries.filter { if case .folder = $0 { return true }; return false }.count }
    var sequences: [IOSFolderSequence] { entries.compactMap { if case .sequence(let s) = $0 { return s }; return nil } }
    var clipCount: Int { entries.count - subfolderCount }
}

enum IOSFolderScanner {
    static let stillExtensions: Set<String> = [
        "exr", "sxr", "dpx", "cin", "hdr", "hdri", "png", "jpg", "jpeg", "tif", "tiff",
        "heic", "heif", "jxl", "bmp", "gif", "tga", "webp", "psd"
    ]

    static func scan(_ folder: URL) -> IOSFolderListing {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        var folders: [URL] = []
        var movies: [URL] = []
        var stills: [URL] = []
        for url in contents {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { folders.append(url); continue }
            let ext = url.pathExtension.lowercased()
            if MovieSource.isMovieFile(url) { movies.append(url) }
            else if stillExtensions.contains(ext) { stills.append(url) }
        }

        // Group numbered stills by (prefix, extension, padding width).
        struct Key: Hashable { let prefix: String; let ext: String }
        var groups: [Key: [(url: URL, digits: String)]] = [:]
        var unnumbered: [URL] = []
        for url in stills {
            let stem = url.deletingPathExtension().lastPathComponent
            let digits = String(stem.reversed().prefix(while: { $0.isNumber }).reversed())
            if digits.isEmpty {
                unnumbered.append(url)
            } else {
                let prefix = String(stem.dropLast(digits.count))
                groups[Key(prefix: prefix, ext: url.pathExtension.lowercased()), default: []].append((url, digits))
            }
        }

        var sequences: [IOSFolderSequence] = []
        for (key, members) in groups {
            if members.count < 2 {
                unnumbered.append(contentsOf: members.map { $0.url })
                continue
            }
            let sorted = members.sorted { (Int($0.digits) ?? 0) < (Int($1.digits) ?? 0) }
            let width = sorted.map { $0.digits.count }.max() ?? 1
            let lo = Int(sorted.first!.digits) ?? 0
            let hi = Int(sorted.last!.digits) ?? 0
            let extName = sorted.first!.url.pathExtension
            let name = "\(key.prefix)[\(pad(lo, width))\u{2013}\(pad(hi, width))].\(extName)"
            sequences.append(IOSFolderSequence(id: folder.path + "/" + name, name: name,
                                               frames: sorted.map { $0.url }, ext: extName))
        }

        let byName: (URL, URL) -> Bool = {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        var entries: [IOSFolderEntry] = folders.sorted(by: byName).map { .folder($0) }
        entries += sequences.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { .sequence($0) }
        entries += movies.sorted(by: byName).map { .movie($0) }
        entries += unnumbered.sorted(by: byName).map { .still($0) }
        return IOSFolderListing(folder: folder, entries: entries)
    }

    static func pad(_ n: Int, _ width: Int) -> String {
        String(format: "%0\(max(width, 1))d", n)
    }
}

struct IOSFolderBrowserView: View {
    let root: URL
    @Bindable var engine: IOSImageEngine
    @Environment(\.dismiss) private var dismiss
    @State private var path: [URL] = []

    var body: some View {
        NavigationStack(path: $path) {
            listing(for: root)
                .navigationDestination(for: URL.self) { folder in
                    listing(for: folder)
                }
        }
        .preferredColorScheme(.dark)
    }

    private func listing(for folder: URL) -> some View {
        let listing = IOSFolderScanner.scan(folder)
        return List {
            if listing.entries.isEmpty {
                Text("No image sequences, movies or images in this folder.")
                    .foregroundStyle(.secondary)
            }
            ForEach(listing.entries) { entry in
                switch entry {
                case .folder(let url):
                    NavigationLink(value: url) {
                        Label(url.lastPathComponent, systemImage: "folder")
                    }
                case .sequence(let seq):
                    Button {
                        open { await engine.openFolderSequence(seq) }
                    } label: {
                        row(icon: "square.stack.3d.down.right", title: seq.name,
                            subtitle: "\(seq.frames.count) frames \u{00B7} \(seq.ext.uppercased())")
                    }
                case .movie(let url):
                    Button {
                        open { await engine.loadImage(from: url) }
                    } label: {
                        row(icon: "film", title: url.lastPathComponent, subtitle: "Movie \u{00B7} \(url.pathExtension.uppercased())")
                    }
                case .still(let url):
                    Button {
                        open { await engine.loadImage(from: url) }
                    } label: {
                        row(icon: "photo", title: url.lastPathComponent, subtitle: "Image \u{00B7} \(url.pathExtension.uppercased())")
                    }
                }
            }
        }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func row(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func open(_ action: @escaping () async -> Void) {
        dismiss()
        Task { await action() }
    }
}
