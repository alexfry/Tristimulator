//
//  IOSContentView.swift
//  TristimulatoriOS
//
//  Touch adaptation of the desktop document window (DocumentContentView):
//  the image fills the screen, the desktop toolbar controls (Exposure,
//  HDR/SDR, channel indicator, OCIO Pipeline) float over the top as a glass
//  bar, and the desktop ImageInfoBar pill floats over the bottom. Tapping the
//  image toggles the chrome, like the desktop full-screen auto-hide.
//

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct IOSContentView: View {
    @Bindable var engine: IOSImageEngine
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showChrome = true
    @State private var showFileImporter = false
    @State private var showPipeline = false
    @State private var showEDRInfo = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    private var supportedImportTypes: [UTType] {
        var types: [UTType] = [.image, .exr, .dpx, .cineon, .hdr, .data]
        if let jxl = UTType(filenameExtension: "jxl") { types.append(jxl) }
        return types
    }

    private var isRegular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if engine.sourceTexture != nil {
                IOSMetalEDRView(engine: engine) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showChrome.toggle()
                    }
                }
                .ignoresSafeArea()
                .contextMenu { channelMenuItems }
            } else {
                emptyState
            }

            if engine.isLoading {
                ProgressView("Decoding…")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .compatGlass(in: RoundedRectangle(cornerRadius: 14))
            }

            if engine.sourceTexture != nil {
                // Chrome stays inside the safe area (Dynamic Island, home
                // indicator, landscape sensor housing) and is inset further
                // from the curved display corners.
                VStack(spacing: 0) {
                    if showChrome {
                        topBar
                            .transition(.opacity)
                    }
                    Spacer()
                    if let err = engine.statusError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.red.opacity(0.8), in: Capsule())
                            .padding(.bottom, 8)
                    }
                    if showChrome, let info = engine.imageInfo {
                        ScrollView(.horizontal, showsIndicators: false) {
                            IOSImageInfoBar(engine: engine, info: info)
                                .padding(.horizontal, 12)
                        }
                        .scrollClipDisabled()
                        .defaultScrollAnchor(.center)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 8)
                .safeAreaPadding(.top, 4)
                .safeAreaPadding(.bottom, 4)
            }
        }
        .statusBarHidden(!showChrome || engine.sourceTexture == nil)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await engine.loadImage(from: url) }
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    let ext = newItem.supportedContentTypes.first?.preferredFilenameExtension ?? "heic"
                    await engine.loadImageData(data, suggestedExtension: ext, displayName: "Photo.\(ext)")
                }
                selectedPhotoItem = nil
            }
        }
        .sheet(isPresented: $showPipeline) {
            IOSColorPipelineView(engine: engine)
                .presentationDetents(isRegular ? [.large] : [.medium, .large])
                .presentationBackground(.regularMaterial)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showEDRInfo) {
            ScrollView {
                IOSEDRInfoView(engine: engine)
                    .padding()
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Channel menu (desktop Image menu items)

    @ViewBuilder private var channelMenuItems: some View {
        ForEach(IOSViewChannel.allCases) { ch in
            Button {
                engine.channel = ch
            } label: {
                if engine.channel == ch {
                    Label(ch.menuTitle, systemImage: "checkmark")
                } else {
                    Text(ch.menuTitle)
                }
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image("AppIconPreview")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityHidden(true)

            Text("Tristimulator")
                .font(.title2.weight(.semibold))

            if let err = engine.statusError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            VStack(spacing: 12) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Open…", systemImage: "folder")
                        .frame(minWidth: 200)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    Label("Open from Photos…", systemImage: "photo.on.rectangle")
                        .frame(minWidth: 200)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding(32)
    }

    // MARK: - Top bar (desktop toolbar / full-screen ImageToolbar)

    private var topBar: some View {
        VStack(spacing: 4) {
            // Window title equivalent
            Text(engine.imageInfo?.filename ?? "Tristimulator")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 40)

            HStack(spacing: 0) {
                // Open menu (File > Open equivalent)
                Menu {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Open…", systemImage: "folder")
                    }
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                        Label("Open from Photos…", systemImage: "photo.on.rectangle")
                    }
                    Divider()
                    Menu("Channel") { channelMenuItems }
                    if !engine.isUsingBundledConfig {
                        Button("Revert to Built-in Config") { engine.revertToBuiltInConfig() }
                    }
                } label: {
                    Image(systemName: "folder")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.borderless)

                Spacer(minLength: 4)

                // Exposure pill
                HStack(spacing: 8) {
                    Text("Exposure:")
                        .font(.caption)
                        .lineLimit(1)
                        .fixedSize()

                    IOSExposureSlider(value: $engine.exposure) { editing in
                        engine.isExposureScrubbing = editing
                    }
                        .frame(minWidth: 80, idealWidth: 200, maxWidth: isRegular ? 200 : .infinity)
                        .frame(height: 24)

                    Text(String(format: "%.1f", engine.exposure))
                        .font(.caption)
                        .monospacedDigit()
                        .frame(width: 35, alignment: .trailing)

                    Button(action: { engine.exposure = 0 }) {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reset exposure")

                    Divider()
                        .frame(height: 16)
                        .padding(.horizontal, 4)

                    Button {
                        showEDRInfo.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sun.max.fill")
                                .foregroundStyle(engine.potentialEDRHeadroom > 1.0 ? .yellow : .primary)
                            Text(engine.potentialEDRHeadroom > 1.0 ? "HDR" : "SDR")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Extended Dynamic Range Info")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .compatGlass(in: Capsule())

                // Channel indicator (desktop principal toolbar item)
                IOSChannelIndicator(channel: engine.channel)
                    .fixedSize()
                    .opacity(engine.channel != .rgb ? 1 : 0)
                    .padding(.leading, 6)
                    .animation(.easeInOut(duration: 0.25), value: engine.channel)

                Spacer(minLength: 4)

                // OCIO Pipeline button
                Button {
                    showPipeline.toggle()
                } label: {
                    Image("opencolorio-icon-white")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Show color pipeline")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }
}

// MARK: - Exposure slider with desktop tick marks (21 ticks, -10…+10)

struct IOSExposureSlider: View {
    @Binding var value: Float
    var onScrubbingChanged: ((Bool) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            Slider(
                value: Binding(get: { Double(value) }, set: { value = Float($0) }),
                in: -10...10
            ) { editing in
                onScrubbingChanged?(editing)
            }
            GeometryReader { geo in
                let inset: CGFloat = 14
                let usable = max(geo.size.width - inset * 2, 1)
                ZStack(alignment: .topLeading) {
                    ForEach(0..<21, id: \.self) { i in
                        Rectangle()
                            .fill(Color.secondary.opacity(i == 10 ? 0.8 : 0.4))
                            .frame(width: 1, height: i == 10 ? 5 : 3)
                            .offset(x: inset + usable * CGFloat(i) / 20.0)
                    }
                }
            }
            .frame(height: 5)
        }
    }
}

// MARK: - Channel indicator (desktop ChannelIndicator)

struct IOSChannelIndicator: View {
    let channel: IOSViewChannel

    private var tintColor: Color {
        switch channel {
        case .red:       return .red
        case .green:     return .green
        case .blue:      return .blue
        case .luma:      return .white
        case .alpha:     return .white
        case .rgb:       return .clear
        }
    }

    var body: some View {
        Text(channel.indicatorLabel)
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(channel == .luma ? Color.black : Color.primary)
            .frame(width: 28, height: 28)
            .compatGlassTintedCircle(tint: tintColor)
    }
}

// MARK: - Info bar pill (desktop ImageInfoBar)

struct IOSImageInfoBar: View {
    @Bindable var engine: IOSImageEngine
    let info: IOSImageInfo

    @State private var storedOffset: CGSize = .zero
    @GestureState private var dragTranslation: CGSize = .zero

    var body: some View {
        HStack(spacing: 14) {
            Label("\(info.width) × \(info.height)", systemImage: "ruler")

            pillDivider()

            Label("\(info.channels) ch", systemImage: "square.stack.3d.up")

            pillDivider()

            Label("\(info.bitDepth)-bit", systemImage: "number")

            pillDivider()

            Label(engine.selectedInputSpace.isEmpty ? info.detectedColorSpace : engine.selectedInputSpace,
                  systemImage: "paintpalette")
                .lineLimit(1)
                .truncationMode(.middle)

            if engine.maxLuminance > 0 {
                let nits = engine.maxLuminance
                pillDivider()
                Label(String(format: "%.0f nits", nits), systemImage: "lightbulb.max")
                    .monospacedDigit()
            }

            if info.layerNames.count > 1 {
                pillDivider()
                Menu {
                    ForEach(info.layerNames, id: \.self) { name in
                        Button(action: { engine.selectedLayer = name }) {
                            if name == engine.selectedLayer {
                                Label(name.isEmpty ? "RGBA" : name, systemImage: "checkmark")
                            } else {
                                Text(name.isEmpty ? "RGBA" : name)
                            }
                        }
                    }
                } label: {
                    Label(engine.selectedLayer.isEmpty ? "RGBA" : engine.selectedLayer,
                          systemImage: "square.stack.layers.below.rectangle")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: 120)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .compatGlass(in: Capsule())
        .offset(x: storedOffset.width + dragTranslation.width,
                y: storedOffset.height + dragTranslation.height)
        .gesture(
            DragGesture(minimumDistance: 2)
                .updating($dragTranslation) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    storedOffset.width += value.translation.width
                    storedOffset.height += value.translation.height
                }
        )
    }

    private func pillDivider() -> some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1, height: 11)
    }
}

// MARK: - EDR info (desktop EDRInfoView)

struct IOSEDRInfoView: View {
    let engine: IOSImageEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "sun.max.fill")
                    .foregroundStyle(.yellow)
                    .font(.title2)
                Text("Extended Dynamic Range Info")
                    .font(.headline)
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                IOSInfoRow(
                    label: "Maximum Potential EDR Headroom",
                    value: String(format: "%.2f", engine.potentialEDRHeadroom),
                    description: "Maximum EDR value this display can achieve"
                )
                IOSInfoRow(
                    label: "Current EDR Headroom",
                    value: String(format: "%.2f", engine.currentEDRHeadroom),
                    description: "Current available EDR headroom"
                )
                IOSInfoRow(
                    label: "HDR Capable",
                    value: engine.potentialEDRHeadroom > 1.0 ? "Yes" : "No",
                    description: "Whether the display supports HDR"
                )
                IOSInfoRow(
                    label: "Display Status",
                    value: engine.potentialEDRHeadroom > 1.0
                        ? "EDR available (Max: \(String(format: "%.1f", engine.potentialEDRHeadroom))x)"
                        : "SDR only",
                    description: "Current display mode information"
                )
            }

            Divider()

            HStack {
                Spacer()
                Button("Refresh") {
                    engine.updateEDRHeadroom()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct IOSInfoRow: View {
    let label: String
    let value: String
    let description: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Text(description)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}
