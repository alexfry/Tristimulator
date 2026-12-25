//
//  QLSourceTextView.swift
//  TristimulatorQuickLook
//
//  Read-only monospaced text preview, used for C++ source that arrives through
//  the public.c-plus-plus-source claim (needed for .cc CDL files) and isn't a
//  CDL. Transparent like the other previews, with adaptive text colour. Large
//  files are cut at "maxBytes" with a note at the end.
//

import AppKit

final class QLSourceTextView: NSView {
    static let maxBytes = 1 << 20     // 1 MB

    private let scrollView = NSScrollView()
    private let textView: NSTextView
    private var compact: Bool?
    private let text: String
    private let footer: String?

    init(frame: NSRect, url: URL) {
        var footer: String?
        var body = ""
        if let handle = try? FileHandle(forReadingFrom: url) {
            let data = (try? handle.read(upToCount: Self.maxBytes)) ?? Data()
            try? handle.close()
            let total = ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize) ?? data.count
            body = Self.decode(data)
            if total > data.count {
                footer = "Showing the first \(Self.megabytes(data.count)) of \(Self.megabytes(total))."
            }
        } else {
            body = "Can't read \(url.lastPathComponent)."
        }
        text = body
        self.footer = footer

        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        textView = NSTextView(frame: NSRect(origin: .zero, size: frame.size), textContainer: container)
        super.init(frame: frame)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]

        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        addSubview(scrollView)
        applyLayout()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyLayout()
    }

    /// Full Quick Look: 12 pt, no wrapping (horizontal scroll), roomy margins.
    /// Finder's preview pane: 9.5 pt, wrapped, tight margins.
    private func applyLayout() {
        let isCompact = QLLUTStyle.isCompact(bounds.size)
        guard isCompact != compact else { return }
        compact = isCompact

        let font = NSFont.monospacedSystemFont(ofSize: isCompact ? 9.5 : 12, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = isCompact ? 1.05 : 1.12
        let content = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: QLLUTStyle.text, .paragraphStyle: para,
        ])
        if let footer {
            content.append(NSAttributedString(string: "\n\n" + footer, attributes: [
                .font: QLLUTStyle.ui(isCompact ? 10 : 11), .foregroundColor: QLLUTStyle.secondaryText,
                .paragraphStyle: para,
            ]))
        }
        textView.textStorage?.setAttributedString(content)
        textView.textContainerInset = isCompact ? NSSize(width: 6, height: 8) : NSSize(width: 16, height: 14)

        let container = textView.textContainer
        if isCompact {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            container?.widthTracksTextView = true
            textView.frame.size.width = scrollView.contentSize.width
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            container?.widthTracksTextView = false
            container?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                              height: CGFloat.greatestFiniteMagnitude)
        }
    }

    /// UTF-8 (dropping up to three trailing bytes of a character cut at the size limit), else Latin-1.
    private static func decode(_ data: Data) -> String {
        for trim in 0...min(3, data.count) {
            if let s = String(data: data.dropLast(trim), encoding: .utf8) {
                return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
            }
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
