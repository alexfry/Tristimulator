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
    @State private var showFolderImporter = false
    @State private var showFolderBrowser = false
    @State private var showPipeline = false
    @State private var showEDRInfo = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var rootSize: CGSize = UIScreen.main.bounds.size

    private var supportedImportTypes: [UTType] {
        var types: [UTType] = [.image, .exr, .dpx, .cineon, .hdr, .data,
                               .movie, .quickTimeMovie, .mpeg4Movie, .avi]
        if let jxl = UTType(filenameExtension: "jxl") { types.append(jxl) }
        return types
    }

    private var isRegular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Measure the root container (full screen) so layout decisions use
            // the real screen size, not a child view's bounds.
            GeometryReader { rootGeo in
                Color.clear
                    .onAppear { rootSize = rootGeo.size }
                    .onChange(of: rootGeo.size) { _, newSize in rootSize = newSize }
            }
            .allowsHitTesting(false)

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
                        topBar(rootWidth: rootSize.width, rootHeight: rootSize.height)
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
                    if showChrome, let seq = engine.sequenceSource {
                        IOSSequenceControlsView(sequence: seq, engine: engine)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                    if showChrome, let movie = engine.movieSource {
                        IOSMovieControlsView(movie: movie, engine: engine)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                    if showChrome, let info = engine.imageInfo {
                        IOSImageInfoBar(engine: engine, info: info)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 16)
                .safeAreaPadding(.top, 4)
                .safeAreaPadding(.bottom, 2)
            }
        }
        .statusBarHidden(!showChrome || engine.sourceTexture == nil)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: supportedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                Task { await engine.openSelection(urls) }
            }
        }
        .fileImporter(
            isPresented: $showFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let folder = urls.first {
                Task {
                    let autoOpened = await engine.openFolder(folder)
                    if !autoOpened { showFolderBrowser = true }
                }
            }
        }
        .sheet(isPresented: $showFolderBrowser) {
            if let folder = engine.activeFolderURL {
                IOSFolderBrowserView(root: folder, engine: engine)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                let isMovie = newItem.supportedContentTypes.contains { $0.conforms(to: .movie) || $0.conforms(to: .video) }
                if isMovie {
                    if let movie = try? await newItem.loadTransferable(type: IOSPickedMovie.self) {
                        await engine.loadImage(from: movie.url, displayNameOverride: "Video.\(movie.url.pathExtension)")
                    }
                } else if let data = try? await newItem.loadTransferable(type: Data.self) {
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
                    Label("Open File…", systemImage: "folder")
                        .frame(minWidth: 200)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    showFolderImporter = true
                } label: {
                    Label("Open Folder…", systemImage: "folder.badge.plus")
                        .frame(minWidth: 200)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                PhotosPicker(selection: $selectedPhotoItem, matching: .any(of: [.images, .videos]), photoLibrary: .shared()) {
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

    /// Wide layouts keep the single desktop-style row; compact portrait splits
    /// the controls into two rows so nothing is cropped or cramped.
    private func topBar(rootWidth: CGFloat, rootHeight: CGFloat) -> some View {
        // Wide single-row layout only when the screen itself is wide enough
        // (landscape iPhone, iPad, Duo). Portrait iPhone always gets two rows.
        let wide = rootWidth >= 560 && rootWidth > rootHeight
        return Group {
            if wide {
                wideTopBar
            } else {
                compactTopBar
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: wide ? 48 : 104)
        .padding(.top, 6)
    }

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var verticalIsCompact: Bool { verticalSizeClass == .compact }

    // Open menu: circular Liquid Glass "+" button
    private var openMenuButton: some View {
        Menu {
            Button {
                showFileImporter = true
            } label: {
                Label("Open File…", systemImage: "folder")
            }
            Button {
                showFolderImporter = true
            } label: {
                Label("Open Folder…", systemImage: "folder.badge.plus")
            }
            if engine.activeFolderURL != nil {
                Button {
                    showFolderBrowser = true
                } label: {
                    Label("Browse Folder…", systemImage: "list.bullet.rectangle")
                }
            }
            PhotosPicker(selection: $selectedPhotoItem, matching: .any(of: [.images, .videos]), photoLibrary: .shared()) {
                Label("Choose from Photos…", systemImage: "photo.on.rectangle")
            }
            Divider()
            Menu("Channel") { channelMenuItems }
            if !engine.isUsingBundledConfig {
                Button("Revert to Built-in Config") { engine.revertToBuiltInConfig() }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 40)
                .compatGlassInteractive(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open")
    }

    private var hdrButton: some View {
        Button {
            showEDRInfo.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sun.max.fill")
                    .foregroundStyle(engine.potentialEDRHeadroom > 1.0 ? .yellow : .primary)
                Text(engine.potentialEDRHeadroom > 1.0 ? "HDR" : "SDR")
                    .font(.caption)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .compatGlassInteractive(in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Extended Dynamic Range Info")
    }

    private var ocioButton: some View {
        Button {
            showPipeline.toggle()
        } label: {
            Image("opencolorio-icon-white")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .compatGlassInteractive(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show color pipeline")
    }

    private var channelBadge: some View {
        IOSChannelIndicator(channel: engine.channel)
            .fixedSize()
            .opacity(engine.channel != .rgb ? 1 : 0)
            .frame(width: engine.channel != .rgb ? nil : 0)
            .animation(.easeInOut(duration: 0.25), value: engine.channel)
    }

    private func exposureControls(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Text("Exposure:")
                .font(.caption)
                .lineLimit(1)
                .fixedSize()

            IOSExposureSlider(value: $engine.exposure) { editing in
                engine.isExposureScrubbing = editing
            }
            .frame(minWidth: 80, idealWidth: 200, maxWidth: compact ? .infinity : 200)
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
        }
    }

    private var compactTopBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                openMenuButton
                Spacer(minLength: 8)
                hdrButton
                channelBadge
                ocioButton
            }
            exposureControls(compact: true)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .compatGlass(in: Capsule())
        }
    }

    private var wideTopBar: some View {
        HStack(spacing: 10) {
            openMenuButton
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                exposureControls(compact: false)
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
            .frame(height: 44)
            .compatGlass(in: Capsule())
            channelBadge
            Spacer(minLength: 8)
            ocioButton
        }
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
        VStack(spacing: 5) {
            HStack(spacing: 12) {
                Label("\(info.width) × \(info.height)", systemImage: "ruler")
                pillDivider()
                Label("\(info.channels) ch", systemImage: "square.stack.3d.up")
                pillDivider()
                Label("\(info.bitDepth)-bit", systemImage: "number")
            }

            HStack(spacing: 12) {
                Label(engine.selectedInputSpace.isEmpty ? info.detectedColorSpace : engine.selectedInputSpace,
                      systemImage: "paintpalette")
                    .lineLimit(1)
                    .truncationMode(.middle)

                if engine.maxLuminance > 0 {
                    pillDivider()
                    Label(String(format: "%.0f nits", engine.maxLuminance), systemImage: "lightbulb.max")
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
                    }
                }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .compatGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
