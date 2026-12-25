#!/usr/bin/env swift
// Regenerate Tristimulator/Assets.xcassets/AppIcon.appiconset from the Icon
// Composer app icon. The PNG set is the fallback icon for Xcode 26 builds,
// whose actool cannot compile this .icon (it uses Xcode 27 Icon Composer
// features). Needs Xcode 27 or later for Icon Composer's ictool.
//
//   xcrun swift Scripts/export_fallback_app_icon.swift
//
// ictool renders the icon full-bleed. Each PNG puts it on the macOS icon grid
// (824 pt artwork centred on a 1024 pt canvas) with a soft drop shadow, which
// matches the legacy .icns actool builds from the .icon. Design generation 26
// is used for the same reason.

import AppKit
import Foundation

let iconName = "NewIcon2_v006_DarkOnly"
let fm = FileManager.default
let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconURL = repo.appendingPathComponent("Tristimulator/\(iconName).icon")
let setURL = repo.appendingPathComponent("Tristimulator/Assets.xcassets/AppIcon.appiconset")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func run(_ path: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    do { try p.run() } catch { fail("could not run \(path): \(error)") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    if p.terminationStatus != 0 { fail("\(path) failed: \(text)") }
    return text
}

let developerDir = run("/usr/bin/xcode-select", ["-p"]).trimmingCharacters(in: .whitespacesAndNewlines)
let ictool = URL(fileURLWithPath: developerDir)
    .deletingLastPathComponent()
    .appendingPathComponent("Applications/Icon Composer.app/Contents/Executables/ictool").path
guard fm.isExecutableFile(atPath: ictool) else {
    fail("Icon Composer's ictool was not found at \(ictool). Select Xcode 27 or later with xcode-select.")
}
guard fm.fileExists(atPath: iconURL.path) else { fail("missing \(iconURL.path)") }

let tmp = fm.temporaryDirectory.appendingPathComponent("tristimulator-icon-\(UUID().uuidString).png")
defer { try? fm.removeItem(at: tmp) }
_ = run(ictool, [iconURL.path, "--export-image", "--output-file", tmp.path,
                 "--platform", "macOS", "--rendition", "Default",
                 "--width", "1024", "--height", "1024", "--scale", "1",
                 "--design-generation", "26"])
guard let artRep = NSBitmapImageRep(data: (try? Data(contentsOf: tmp)) ?? Data()),
      let art = artRep.cgImage else { fail("ictool did not produce a readable PNG") }

func render(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fail("could not create a \(pixels)px context")
    }
    ctx.interpolationQuality = .high
    let unit = size / 1024
    let artRect = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * unit), blur: 32 * unit,
                  color: CGColor(gray: 0, alpha: 0.24))
    ctx.draw(art, in: artRect)
    guard let image = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fail("could not encode a \(pixels)px PNG")
    }
    return png
}

// Replace the whole set so no stale images are left behind.
if let old = try? fm.contentsOfDirectory(at: setURL, includingPropertiesForKeys: nil) {
    for file in old { try? fm.removeItem(at: file) }
}
try? fm.createDirectory(at: setURL, withIntermediateDirectories: true)

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        do { try render(pixels: points * scale).write(to: setURL.appendingPathComponent(name)) }
        catch { fail("could not write \(name): \(error)") }
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try! (json + Data("\n".utf8)).write(to: setURL.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) PNGs to \(setURL.path)")
