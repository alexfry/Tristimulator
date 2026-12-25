
//
//  IOSSequenceControlsView.swift
//  TristimulatoriOS
//
//  Compact Liquid Glass image-sequence transport mirroring the desktop
//  SequenceControlsView: FPS menu, frame back / play-pause / frame forward,
//  on-disk frame numbers, scrubber, loop.
//

import SwiftUI

private let iosSequenceFPSOptions: [(label: String, value: Float)] = [
    ("12 fps", 12), ("23.976 fps", 23.976), ("24 fps", 24), ("25 fps", 25),
    ("29.97 fps", 29.97), ("30 fps", 30), ("48 fps", 48), ("60 fps", 60),
]

struct IOSSequenceControlsView: View {
    @Bindable var sequence: ImageSequenceSource
    let engine: IOSImageEngine
    @State private var scrubIndex: Int? = nil

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Menu {
                    ForEach(iosSequenceFPSOptions, id: \.value) { opt in
                        Button {
                            sequence.frameRate = opt.value
                        } label: {
                            if abs(sequence.frameRate - opt.value) < 0.01 {
                                Label(opt.label, systemImage: "checkmark")
                            } else {
                                Text(opt.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "film")
                            .font(.system(size: 12))
                        Text(fpsLabel(sequence.frameRate))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                    }
                    .frame(minWidth: 64, minHeight: 32)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Playback frame rate")

                Spacer(minLength: 4)

                HStack(spacing: 30) {
                    Button { engine.sequenceStep(false) } label: {
                        Image(systemName: "backward.frame")
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Previous frame")

                    Button { engine.sequenceTogglePlay() } label: {
                        Image(systemName: sequence.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .medium))
                            .frame(width: 26)
                    }
                    .accessibilityLabel(sequence.isPlaying ? "Pause" : "Play")

                    Button { engine.sequenceStep(true) } label: {
                        Image(systemName: "forward.frame")
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Next frame")
                }

                Spacer(minLength: 4)

                Button {
                    sequence.isLooping.toggle()
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(sequence.isLooping ? Color.accentColor : .secondary)
                        .frame(width: 36, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Loop")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .padding(.top, 6)

            HStack(spacing: 8) {
                Text(frameLabel(scrubIndex ?? sequence.currentIndex))
                    .monospacedDigit()
                    .frame(minWidth: 50, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { Double(scrubIndex ?? sequence.currentIndex) },
                        set: { newValue in
                            let idx = Int(newValue.rounded())
                            scrubIndex = idx
                            sequence.seek(to: idx)
                        }
                    ),
                    in: 0...Double(max(sequence.frameCount - 1, 1))
                ) { editing in
                    if !editing { scrubIndex = nil }
                }

                Text(frameLabel(sequence.frameCount - 1))
                    .monospacedDigit()
                    .frame(minWidth: 50, alignment: .leading)

                Text("\(sequence.frameCount) fr")
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 560)
        .compatGlass(in: .rect(cornerRadius: 18))
    }

    private func frameLabel(_ index: Int) -> String {
        guard index >= 0, index < sequence.frameNumbers.count else { return "\(max(0, index))" }
        let num = sequence.frameNumbers[index]
        let maxNum = sequence.frameNumbers.last ?? sequence.frameCount
        let digits = max(maxNum <= 0 ? 1 : Int(log10(Double(maxNum))) + 1, 4)
        return String(format: "%0\(digits)d", num)
    }

    private func fpsLabel(_ fps: Float) -> String {
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 { return "\(Int(rounded)) fps" }
        return String(format: "%.3g fps", fps)
    }
}
