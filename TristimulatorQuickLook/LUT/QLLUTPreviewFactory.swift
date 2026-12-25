//
//  QLLUTPreviewFactory.swift
//  TristimulatorQuickLook
//
//  Builds the preview view for a LUT / CDL / matrix file. Parse failures
//  become an in-preview message rather than a Quick Look error, so the user
//  sees why the file couldn't be shown.
//

import AppKit

@MainActor
enum QLLUTPreviewFactory {
    struct Preview {
        let view: NSView
        let preferredSize: NSSize
    }

    static func makePreview(for url: URL, format: LUTFileFormat, frame: NSRect) -> Preview {
        let name = url.lastPathComponent
        do {
            let data = try Data(contentsOf: url)
            switch format {
            case .cube:
                let lut = try CubeLUTParser.parse(data: data)
                let title = lut.title ?? name
                if let cube = lut.lut3D {
                    guard let view = QLLUT3DPreviewView(frame: frame, cube: cube, shaper: lut.lut1D,
                                                        title: title, fileName: name) else {
                        return message(frame, "Can't draw \(name)", "Metal is not available for the 3D preview.", format)
                    }
                    return Preview(view: view, preferredSize: NSSize(width: 900, height: 700))
                }
                guard let table = lut.lut1D else { throw LUTParseError("No LUT table found") }
                return Preview(view: QLLUT1DView(frame: frame, table: table, title: title, fileName: name, formatName: "Cube 1D"),
                               preferredSize: NSSize(width: 880, height: 640))

            case .spi1d:
                let table = try Spi1DParser.parse(data: data)
                return Preview(view: QLLUT1DView(frame: frame, table: table, title: name, fileName: name, formatName: "SPI 1D"),
                               preferredSize: NSSize(width: 880, height: 640))

            case .spi3d:
                let cube = try Spi3DParser.parse(data: data)
                guard let view = QLLUT3DPreviewView(frame: frame, cube: cube, shaper: nil,
                                                    title: "SPILUT 1.0", fileName: name) else {
                    return message(frame, "Can't draw \(name)", "Metal is not available for the 3D preview.", format)
                }
                return Preview(view: view, preferredSize: NSSize(width: 900, height: 700))

            case .cdl, .cc, .ccc:
                let doc = try CDLParser.parse(data: data)
                if doc.corrections.count == 1 {
                    return Preview(view: QLCDLSingleView(frame: frame, correction: doc.corrections[0], document: doc,
                                                         fileName: name, formatName: format.displayName),
                                   preferredSize: NSSize(width: 900, height: 560))
                }
                return Preview(view: QLCDLContactSheetView(frame: frame, document: doc, fileName: name, formatName: format.displayName),
                               preferredSize: NSSize(width: 900, height: 680))

            case .spimtx:
                let matrix = try SpiMtxParser.parse(data: data)
                return Preview(view: QLSpiMtxView(frame: frame, matrix: matrix, fileName: name),
                               preferredSize: NSSize(width: 700, height: 440))
            }
        } catch let error as LUTParseError {
            return message(frame, "Can't preview \(name)", error.description, format)
        } catch {
            return message(frame, "Can't preview \(name)", error.localizedDescription, format)
        }
    }

    /// Files typed public.c-plus-plus-source (.cc .cpp .cxx .cp .c++): CDL XML, judged from
    /// the first 1 KB, gets the CDL preview; anything else is shown as monospaced source.
    static func makeCDLOrSourcePreview(for url: URL, frame: NSRect) -> Preview {
        var head = Data()
        if let handle = try? FileHandle(forReadingFrom: url) {
            head = (try? handle.read(upToCount: CDLSniffer.sniffLength)) ?? Data()
            try? handle.close()
        }
        if CDLSniffer.looksLikeCDL(head) {
            return makePreview(for: url, format: .cc, frame: frame)
        }
        return Preview(view: QLSourceTextView(frame: frame, url: url),
                       preferredSize: NSSize(width: 900, height: 700))
    }

    private static func message(_ frame: NSRect, _ title: String, _ text: String, _ format: LUTFileFormat) -> Preview {
        Preview(view: QLLUTMessageView(frame: frame, title: title, message: text, detail: format.displayName),
                preferredSize: NSSize(width: 640, height: 360))
    }
}
