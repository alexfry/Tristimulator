
//
//  IOSMovieControlsView.swift
//  TristimulatoriOS
//
//  Compact Liquid Glass movie transport mirroring the desktop MovieControlsView:
//  mute toggle, frame back / play-pause / frame forward, loop; timecode,
//  scrubber and duration.
//

import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable

struct IOSMovieControlsView: View {
    let movie: MovieSource
    let engine: IOSImageEngine
    @State private var scrubTime: Double? = nil
    @State private var volumeBeforeMute: Float = 1.0

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Button {
                    if movie.volume > 0 {
                        volumeBeforeMute = movie.volume
                        movie.volume = 0
                    } else {
                        movie.volume = volumeBeforeMute > 0 ? volumeBeforeMute : 1
                    }
                } label: {
                    Image(systemName: volumeIcon)
                        .font(.system(size: 14))
                        .frame(width: 36, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(movie.volume > 0 ? "Mute" : "Unmute")

                Spacer(minLength: 4)

                HStack(spacing: 30) {
                    Button { engine.movieStep(false) } label: {
                        Image(systemName: "backward.frame")
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Previous frame")

                    Button {
                        movie.isPlaying ? movie.pause() : movie.play()
                    } label: {
                        Image(systemName: movie.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .medium))
                            .frame(width: 26)
                    }
                    .accessibilityLabel(movie.isPlaying ? "Pause" : "Play")

                    Button { engine.movieStep(true) } label: {
                        Image(systemName: "forward.frame")
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Next frame")
                }

                Spacer(minLength: 4)

                Button {
                    movie.isLooping.toggle()
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(movie.isLooping ? Color.accentColor : .secondary)
                        .frame(width: 36, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Loop")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .padding(.top, 6)

            HStack(spacing: 8) {
                Text(Self.formatTimecode(scrubTime ?? movie.currentTime, fps: movie.frameRate))
                    .monospacedDigit()
                    .frame(minWidth: 74, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { scrubTime ?? movie.currentTime },
                        set: { newValue in
                            scrubTime = newValue
                            movie.seek(to: newValue)
                        }
                    ),
                    in: 0...max(movie.duration, 0.01),
                    onEditingChanged: { editing in
                        if !editing { scrubTime = nil }
                    }
                )

                Text(Self.formatTimecode(movie.duration, fps: movie.frameRate))
                    .monospacedDigit()
                    .frame(minWidth: 74, alignment: .leading)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 560)
        .compatGlass(in: .rect(cornerRadius: 18))
    }

    private var volumeIcon: String {
        switch movie.volume {
        case 0:          return "speaker.slash.fill"
        case ..<0.4:     return "speaker.wave.1.fill"
        case ..<0.75:    return "speaker.wave.2.fill"
        default:         return "speaker.wave.3.fill"
        }
    }

    /// SMPTE timecode HH:MM:SS:FF, same as desktop.
    static func formatTimecode(_ seconds: Double, fps: Float) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00:00:00" }
        let r = max(Int(fps.rounded()), 1)
        let totalFrames = Int((seconds * Double(r)).rounded())
        let ff = totalFrames % r
        let totalSecs = totalFrames / r
        return String(format: "%02d:%02d:%02d:%02d", totalSecs / 3600, (totalSecs / 60) % 60, totalSecs % 60, ff)
    }
}

/// File-based transferable so videos picked from Photos are copied to a temp file.
struct IOSPickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("tristimulator-video-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return IOSPickedMovie(url: dest)
        }
    }
}
