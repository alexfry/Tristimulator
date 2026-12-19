//
//  IOSContentView.swift
//  TristimulatoriOS
//

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct IOSContentView: View {
    @Bindable var engine: IOSImageEngine
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showHUD = true
    @State private var showFileImporter = false
    @State private var showPipelineSheet = false
    @State private var showInfoSheet = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    private var supportedImportTypes: [UTType] {
        var types: [UTType] = [.image, .exr, .dpx, .cineon, .hdr, .data]
        if let jxl = UTType(filenameExtension: "jxl") { types.append(jxl) }
        return types
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if engine.sourceTexture != nil {
                IOSMetalEDRView(engine: engine) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showHUD.toggle()
                    }
                }
                .ignoresSafeArea()
            } else {
                emptyLandingView
            }

            if engine.isLoading {
                ProgressView("Decoding...")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }

            if showHUD && engine.sourceTexture != nil {
                VStack(spacing: 0) {
                    topHUDBar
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
                    bottomHUDBar
                }
                .transition(.opacity)
            }
        }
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
        .sheet(isPresented: $showPipelineSheet) {
            IOSPipelineSheet(engine: engine)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showInfoSheet) {
            IOSImageInfoSheet(engine: engine)
                .presentationDetents([.medium, .large])
        }
    }

    private var emptyLandingView: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(.white.opacity(0.9))
                Text("Tristimulator")
                    .font(.largeTitle.weight(.semibold))
                Text("OpenEXR & OpenColorIO \(engine.ocioVersion)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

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
                    Label("Open from Files", systemImage: "folder")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    Label("Open from Photos", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                if engine.hasSampleEXR {
                    Button {
                        Task { await engine.loadSampleEXR() }
                    } label: {
                        Label("Load Sample EXR", systemImage: "sparkles")
                            .frame(maxWidth: 260)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }

            edrBadge
                .padding(.top, 8)
        }
        .padding(32)
    }

    private var edrBadge: some View {
        let isHDR = engine.potentialEDRHeadroom > 1.05
        let label = isHDR
            ? String(format: "EDR %.1f× (max %.1f×)", engine.currentEDRHeadroom, engine.potentialEDRHeadroom)
            : "SDR 1.0×"
        return Text(label)
            .font(.caption2.monospacedDigit().weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isHDR ? Color.orange.opacity(0.25) : Color.white.opacity(0.12), in: Capsule())
            .foregroundStyle(isHDR ? .orange : .secondary)
    }

    private var topHUDBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(engine.imageInfo?.filename ?? "Untitled")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let info = engine.imageInfo {
                        Text("\(info.width)×\(info.height)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    edrBadge
                }
            }

            Spacer(minLength: 8)

            Button {
                showFileImporter = true
            } label: {
                Image(systemName: "folder")
            }
            .accessibilityLabel("Open from Files")

            PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                Image(systemName: "photo")
            }
            .accessibilityLabel("Open from Photos")

            Button {
                showInfoSheet = true
            } label: {
                Image(systemName: "info.circle")
            }
            .accessibilityLabel("Image Info")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var bottomHUDBar: some View {
        VStack(spacing: 10) {
            // Exposure row
            HStack(spacing: 10) {
                Button {
                    engine.exposure = 0.0
                } label: {
                    Text(String(format: "%+.1f EV", engine.exposure))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .frame(width: 64)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Slider(value: $engine.exposure, in: -10...10, step: 0.1)
                    .tint(.white)
            }

            // Channel pills + OCIO pipeline button
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(IOSViewChannel.allCases) { ch in
                            Button {
                                engine.channel = ch
                            } label: {
                                Text(ch.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        engine.channel == ch ? Color.white : Color.white.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(engine.channel == ch ? .black : .white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    showPipelineSheet = true
                } label: {
                    Label(
                        horizontalSizeClass == .regular ? "\(engine.selectedView)" : "OCIO",
                        systemImage: "slider.horizontal.3"
                    )
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: horizontalSizeClass == .regular ? 640 : .infinity)
    }
}

private struct IOSPipelineSheet: View {
    @Bindable var engine: IOSImageEngine
    @Environment(\.dismiss) private var dismiss
    @State private var spaceSearch = ""

    private var filteredSpaces: [String] {
        let q = spaceSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return engine.availableColorSpaces }
        return engine.availableColorSpaces.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Display & View") {
                    Picker("Display", selection: $engine.selectedDisplay) {
                        ForEach(engine.availableDisplays, id: \.self) { disp in
                            Text(disp).tag(disp)
                        }
                    }
                    Picker("View", selection: $engine.selectedView) {
                        ForEach(engine.availableViews, id: \.self) { view in
                            Text(view).tag(view)
                        }
                    }
                }

                if let layers = engine.imageInfo?.layerNames, layers.count > 1 {
                    Section("EXR Layer") {
                        Picker("Layer", selection: $engine.selectedLayer) {
                            ForEach(layers, id: \.self) { layer in
                                Text(layer.isEmpty ? "RGBA (default)" : layer).tag(layer)
                            }
                        }
                    }
                }

                Section("Input Color Space (\(engine.availableColorSpaces.count))") {
                    TextField("Filter color spaces...", text: $spaceSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    ForEach(filteredSpaces, id: \.self) { space in
                        Button {
                            engine.selectedInputSpace = space
                        } label: {
                            HStack {
                                Text(space)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if space == engine.selectedInputSpace {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("OCIO Pipeline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct IOSImageInfoSheet: View {
    let engine: IOSImageEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let info = engine.imageInfo {
                    Section("Image") {
                        LabeledContent("File", value: info.filename)
                        LabeledContent("Dimensions", value: "\(info.width) × \(info.height)")
                        LabeledContent("Channels", value: "\(info.channels)")
                        LabeledContent("Bit Depth", value: "\(info.bitDepth)-bit")
                        LabeledContent("Detected Space", value: info.detectedColorSpace.isEmpty ? "Unspecified" : info.detectedColorSpace)
                        LabeledContent("HDR Source", value: info.isHDR ? "Yes" : "No")
                    }
                }

                Section("Display & OCIO") {
                    LabeledContent("OpenColorIO", value: engine.ocioVersion)
                    LabeledContent("Config", value: engine.ocioConfigName)
                    LabeledContent("Input Space", value: engine.selectedInputSpace)
                    LabeledContent("Display", value: engine.selectedDisplay)
                    LabeledContent("View", value: engine.selectedView)
                    LabeledContent("Metal Surface", value: engine.metalSurfaceIdentifier)
                    LabeledContent("Current EDR", value: String(format: "%.2f×", engine.currentEDRHeadroom))
                    LabeledContent("Potential EDR", value: String(format: "%.2f×", engine.potentialEDRHeadroom))
                }

                if let attrs = engine.imageInfo?.attributes, !attrs.isEmpty {
                    Section("Metadata (\(attrs.count))") {
                        ForEach(attrs.keys.sorted(), id: \.self) { key in
                            LabeledContent(key, value: attrs[key] ?? "")
                        }
                    }
                }
            }
            .navigationTitle("Image Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
