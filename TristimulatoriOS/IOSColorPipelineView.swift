//
//  IOSColorPipelineView.swift
//  TristimulatoriOS
//
//  Touch adaptation of the desktop ColorPipelineNodeView popover: the same
//  "Color Pipeline" node stack (Config → Source → Working Space → Display →
//  Screen), connected by the same ConnectionLine, using the shared
//  GlassCompat styling (compatGlassInteractive nodes, GlassSegmentedPicker).
//

import SwiftUI
import UniformTypeIdentifiers

struct IOSColorPipelineView: View {
    @Bindable var engine: IOSImageEngine
    @Environment(\.dismiss) private var dismiss

    @State private var showConfigImporter = false
    @State private var nitsEditText: String = ""
    @FocusState private var nitsFieldFocused: Bool

    private var familyTree: IOSColorSpaceFamilyNode { engine.colorSpaceFamilyTree() }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 20) {
                VStack(spacing: 0) {
                    // Header
                    HStack {
                        Spacer()
                        Text("Color Pipeline")
                            .font(.headline)
                        Spacer()
                    }
                    .overlay(alignment: .trailing) {
                        Button("Done") { dismiss() }
                            .font(.subheadline)
                    }
                    .padding(.top)
                    .padding(.horizontal)

                    // Nodes container with connectors
                    VStack(spacing: 0) {
                        configNode
                            .compatGlassInteractive(in: .rect(cornerRadius: 16))
                        IOSConnectionLine()
                        sourceNode
                            .compatGlassInteractive(in: .rect(cornerRadius: 16))
                        IOSConnectionLine()
                        workingSpaceNode
                            .compatGlassInteractive(in: .rect(cornerRadius: 16))
                        IOSConnectionLine()
                        displayNode
                            .compatGlassInteractive(in: .rect(cornerRadius: 16))
                        IOSConnectionLine()
                        screenNode
                            .compatGlass(in: .rect(cornerRadius: 12))
                    }
                    .padding(.horizontal)
                    .padding(.bottom)
                    .transaction { $0.animation = nil }
                }
            }
        }
        .fileImporter(isPresented: $showConfigImporter, allowedContentTypes: [.data, .item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                engine.loadConfig(from: url)
            }
        }
    }

    // MARK: - Config

    private var configNode: some View {
        IOSColorNodeView(title: "Config", subtitle: "OpenColorIO Configuration") {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(engine.configDisplayPath.isEmpty ? "OCIO Config Path" : engine.configDisplayPath)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))

                    Button { showConfigImporter = true } label: {
                        Image(systemName: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Browse for OCIO config file")

                    Button {
                        if engine.isUsingBundledConfig { engine.revertToBuiltInConfig() }
                        else { engine.revertToBuiltInConfig() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reload OCIO config")
                    .contextMenu {
                        Button("Revert to Built-in Config") { engine.revertToBuiltInConfig() }
                    }
                }

                if engine.ocioConfig != nil {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption2)
                            Text("Config loaded")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let description = engine.ocioConfig?.configInfo {
                            Text(description)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Source

    private var sourceNode: some View {
        IOSColorNodeView(title: "Source", subtitle: "Input Color Space") {
            VStack(spacing: 12) {
                GlassSegmentedPicker(
                    selection: $engine.sourceInverseDisplayMode,
                    options: [
                        (false, "Color Space"),
                        (true, "Inverse Display"),
                    ]
                ) { inverse in
                    if inverse, engine.sourceInverseDisplay.isEmpty, let config = engine.ocioConfig {
                        let defaultDisplay = config.defaultDisplay()
                        if !defaultDisplay.isEmpty {
                            engine.sourceInverseDisplay = defaultDisplay
                        }
                    }
                }
                .fixedSize()

                Divider()

                if !engine.sourceInverseDisplayMode {
                    IOSFamilyColorSpaceMenu(
                        label: "Source Space",
                        selection: $engine.selectedInputSpace,
                        familyTree: familyTree
                    )
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Display to Invert")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Picker("", selection: $engine.sourceInverseDisplay) {
                            ForEach(engine.availableDisplays, id: \.self) { display in
                                Text(display).tag(display)
                            }
                        }
                        .labelsHidden()

                        if !engine.sourceInverseDisplay.isEmpty {
                            Text("View to Invert")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            Picker("", selection: $engine.sourceInverseView) {
                                ForEach(engine.views(forDisplay: engine.sourceInverseDisplay), id: \.self) { view in
                                    Text(view).tag(view)
                                }
                            }
                            .labelsHidden()
                        }

                        HStack(spacing: 4) {
                            Image(systemName: "info.circle")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("Inverts display/view transform to get scene-referred data")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.top, 4)
                    }
                }

                // Image metadata disclosure
                if let info = engine.imageInfo {
                    Divider()
                    DisclosureGroup {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                IOSMetadataRow(label: "File", value: info.filename)
                                IOSMetadataRow(label: "Dimensions", value: "\(info.width) × \(info.height)")
                                IOSMetadataRow(label: "Color Space", value: info.detectedColorSpace)
                                IOSMetadataRow(label: "Bit Depth", value: "\(info.bitDepth)-bit")
                                IOSMetadataRow(label: "HDR", value: info.isHDR ? "Yes" : "No")
                                if engine.maxLuminance > 0 {
                                    IOSMetadataRow(label: "Max Luminance", value: String(format: "%.0f nits", engine.maxLuminance))
                                }
                                if !info.attributes.isEmpty {
                                    Divider().padding(.vertical, 4)
                                    Text("Attributes")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                    ForEach(info.attributes.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                                        IOSMetadataRow(label: key, value: value)
                                            .font(.caption2)
                                    }
                                }
                            }
                            .padding(.trailing, 4)
                        }
                        .scrollIndicators(.hidden)
                        .frame(height: 200)
                    } label: {
                        Label("Image Info", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Working Space

    private var workingSpaceNode: some View {
        IOSColorNodeView(title: "Working Space", subtitle: "Intermediate Color Space") {
            IOSFamilyColorSpaceMenu(
                label: "Working Space",
                selection: $engine.selectedWorkingSpace,
                familyTree: familyTree
            )
        }
    }

    // MARK: - Display

    private var displayNode: some View {
        IOSColorNodeView(title: "Display", subtitle: "Output Transform") {
            VStack(spacing: 8) {
                GlassSegmentedPicker(
                    selection: $engine.dynamicACES2Mode,
                    options: [
                        (false, "Config"),
                        (true, "ACES2"),
                    ]
                )
                .fixedSize()

                Divider()

                if engine.dynamicACES2Mode {
                    aces2Controls
                } else {
                    Picker("Display", selection: $engine.selectedDisplay) {
                        ForEach(engine.availableDisplays, id: \.self) { display in
                            Text(display).tag(display)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: engine.selectedDisplay) { _, newValue in
                        if !engine.dynamicACES2Mode {
                            engine.selectedMetalColorSpace = DisplaySurfaceMapping.shared.surface(forDisplay: newValue)
                        }
                    }

                    if !engine.selectedDisplay.isEmpty {
                        Picker("View", selection: $engine.selectedView) {
                            ForEach(engine.availableViews, id: \.self) { view in
                                Text(view).tag(view)
                            }
                        }
                        .labelsHidden()
                    }
                }
            }
        }
    }

    private var aces2Controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Limiting Primaries")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Picker("", selection: $engine.dynamicACES2Gamut) {
                    ForEach(IOSACES2Gamut.allCases) { gamut in
                        Text(gamut.rawValue).tag(gamut)
                    }
                }
                .labelsHidden()
            }

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "sun.max.fill")
                    .foregroundStyle(.yellow)
                    .font(.caption2)
                Text("Target")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 2) {
                    TextField("", text: $nitsEditText)
                        .font(.caption2.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                        .frame(width: 48)
                        .textFieldStyle(.plain)
                        .focused($nitsFieldFocused)
                        .disabled(engine.dynamicACES2AutoNits)
                        .foregroundStyle(engine.dynamicACES2AutoNits ? Color.secondary : Color.primary)
                        .onSubmit { commitNitsEdit() }
                        .onChange(of: nitsFieldFocused) { _, focused in
                            if !focused { commitNitsEdit() }
                        }
                        .onChange(of: engine.effectiveACES2PeakNits) { _, v in
                            if !nitsFieldFocused { nitsEditText = "\(Int(v))" }
                        }
                        .onAppear { nitsEditText = "\(Int(engine.dynamicACES2AutoNits ? engine.effectiveACES2PeakNits : engine.dynamicACES2TargetNits))" }
                        .onChange(of: engine.dynamicACES2AutoNits) { _, _ in
                            nitsEditText = "\(Int(engine.dynamicACES2AutoNits ? engine.effectiveACES2PeakNits : engine.dynamicACES2TargetNits))"
                        }
                    Text("nits")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Toggle(isOn: $engine.dynamicACES2AutoNits) {
                Text("Auto from current EDR headroom")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)

            let snapTs: [Double] = [
                0.0,
                log10(2.0) / 2.0,
                log10(5.0) / 2.0,
                0.5,
                log10(20.0) / 2.0,
                log10(40.0) / 2.0,
                1.0,
            ]
            let logNitsBinding = Binding<Double>(
                get: {
                    let nits = Double(engine.dynamicACES2AutoNits ? engine.effectiveACES2PeakNits : engine.dynamicACES2TargetNits)
                    return log10(max(nits, 100) / 100.0) / 2.0
                },
                set: { t in
                    let snapped: Double
                    if let nearest = snapTs.min(by: { abs($0 - t) < abs($1 - t) }), abs(nearest - t) < 0.04 {
                        snapped = nearest
                    } else {
                        snapped = t
                    }
                    let nits = Float((100.0 * pow(10.0, snapped * 2.0)).rounded())
                    engine.dynamicACES2TargetNits = min(10000, max(100, nits))
                    nitsEditText = "\(Int(nits))"
                }
            )
            let ticks: [(t: Double, label: String)] = [
                (snapTs[0], "100"), (snapTs[1], "200"), (snapTs[2], "500"), (snapTs[3], "1K"),
                (snapTs[4], "2K"), (snapTs[5], "4K"), (snapTs[6], "10K"),
            ]
            VStack(spacing: 0) {
                Slider(value: logNitsBinding, in: 0...1) { editing in
                    if !editing { engine.rebuildPipelinePublic() }
                }
                .disabled(engine.dynamicACES2AutoNits)
                GeometryReader { geo in
                    let inset = 10.5
                    let usable = geo.size.width - inset * 2
                    ZStack(alignment: .topLeading) {
                        ForEach(ticks, id: \.label) { tick in
                            VStack(spacing: 1) {
                                Rectangle()
                                    .frame(width: 1, height: 4)
                                    .foregroundStyle(Color.secondary.opacity(0.4))
                                Text(tick.label)
                                    .font(.system(size: 7))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(width: 1)
                            .offset(x: inset + usable * tick.t)
                        }
                    }
                }
                .frame(height: 20)
            }

            let headroom = engine.currentEDRHeadroom
            HStack(spacing: 4) {
                Text("Current EDR headroom:")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(String(format: "~%.0f nits  (×%.1f)", Double(headroom) * 100, Double(headroom)))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commitNitsEdit() {
        if let v = Float(nitsEditText.trimmingCharacters(in: .whitespaces)) {
            engine.dynamicACES2TargetNits = min(10000, max(100, v))
            if !engine.dynamicACES2AutoNits { engine.rebuildPipelinePublic() }
        }
        nitsEditText = "\(Int(engine.dynamicACES2AutoNits ? engine.effectiveACES2PeakNits : engine.dynamicACES2TargetNits))"
    }

    // MARK: - Screen

    private var screenNode: some View {
        IOSColorNodeView(title: "Screen", subtitle: "Metal Surface Output") {
            VStack(spacing: 8) {
                Picker("Metal Color Space", selection: $engine.selectedMetalColorSpace) {
                    Text("Display P3").tag("displayP3")
                    Text("Display P3 (Extended)").tag("extendedDisplayP3")
                    Text("Display P3 (Linear)").tag("linearDisplayP3")
                    Text("Display P3 (Extended Linear)").tag("extendedLinearDisplayP3")
                    Text("sRGB").tag("sRGB")
                    Text("sRGB (Extended)").tag("extendedSRGB")
                    Text("sRGB (Linear)").tag("linearSRGB")
                    Text("sRGB (Extended Linear)").tag("extendedLinearSRGB")
                    Text("Generic RGB Linear").tag("genericRGBLinear")
                    Text("Adobe RGB (1998)").tag("adobeRGB1998")
                    Text("DCI-P3").tag("dcip3")
                    Text("ITU-R BT.709").tag("itur_709")
                    Text("ITU-R BT.2020").tag("itur_2020")
                    Text("ITU-R BT.2100 (HLG)").tag("itur_2100_HLG")
                    Text("ITU-R BT.2100 (PQ)").tag("itur_2100_PQ")
                    Text("ROMM RGB").tag("rommrgb")
                    Text("Gray (Extended)").tag("extendedGray")
                    Text("Gray (Linear)").tag("linearGray")
                    Text("Gray (Extended Linear)").tag("extendedLinearGray")
                }
                .labelsHidden()

                HStack {
                    Image(systemName: "display")
                        .font(.title3)
                    Text("Metal Surface")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Desktop-mirrored node chrome

struct IOSColorNodeView<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            content
                .frame(maxWidth: .infinity)
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

struct IOSConnectionLine: View {
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
            Rectangle()
                .fill(.secondary.opacity(0.6))
                .frame(width: 3, height: 24)
        }
        .frame(height: 36)
    }
}

struct IOSMetadataRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.caption)
    }
}

/// Menu-based colour space picker with hierarchical submenus based on OCIO family paths
/// (desktop FamilyColorSpaceMenu).
struct IOSFamilyColorSpaceMenu: View {
    let label: String
    @Binding var selection: String
    let familyTree: IOSColorSpaceFamilyNode

    var body: some View {
        Menu {
            ForEach(familyTree.colorSpaces, id: \.self) { space in
                spaceButton(space)
            }
            ForEach(familyTree.children) { child in
                nodeMenu(child)
            }
        } label: {
            Text(selection.isEmpty ? label : selection)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.button)
    }

    private func nodeMenu(_ node: IOSColorSpaceFamilyNode) -> AnyView {
        AnyView(
            Menu(node.name) {
                ForEach(node.colorSpaces, id: \.self) { space in
                    spaceButton(space)
                }
                ForEach(node.children) { child in
                    nodeMenu(child)
                }
            }
        )
    }

    @ViewBuilder
    private func spaceButton(_ space: String) -> some View {
        Button {
            selection = space
        } label: {
            if space == selection {
                Label(space, systemImage: "checkmark")
            } else {
                Text(space)
            }
        }
    }
}
