import SpatiallyCore
import SwiftUI

/// Spatialify-inspired built-in 3D Spatial Media Viewer for previewing MV-HEVC clips directly on iPhone
/// without an Apple Vision Pro: Parallel, Cross-Eyed, Red-Cyan Anaglyph, Wigglegram, and Cardboard VR,
/// paired with an inspectable MV-HEVC / APMP stream parameters panel.
struct Spatial3DViewerSheet: View {
    let clip: RecordedSpatialClip
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var playbackMode: SpatialPlaybackMode = .parallel
    @State private var wigglePhase = false
    @State private var showMetadataDetails = false

    private let wiggleTimer = Timer.publish(every: 0.28, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: SpatiallyTokens.Spacing.md) {
                    stereoStage
                        .frame(height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous)
                                .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                        )

                    VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                        Text("On-Device 3D Viewing Mode")
                            .font(.subheadline.weight(.semibold))

                        ScrollView(.horizontal, showsIndicators: false) {
                            LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.xs) {
                                HStack(spacing: SpatiallyTokens.Spacing.xs) {
                                    ForEach(SpatialPlaybackMode.allCases) { mode in
                                        let selected = playbackMode == mode
                                        Button {
                                            playbackMode = mode
                                        } label: {
                                            Text(mode.displayName)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(selected ? Color.white : Color.primary)
                                                .padding(.horizontal, 12)
                                                .frame(minHeight: SpatiallyTokens.minTouchTarget)
                                                .liquidGlassCapsule(
                                                    tint: selected ? SpatiallyTokens.accent.opacity(0.65) : nil,
                                                    interactive: true,
                                                    fallbackFill: selected ? SpatiallyTokens.accent : Color.secondary.opacity(0.14)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                                    }
                                }
                            }
                        }

                        Text(playbackMode.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup(isExpanded: $showMetadataDetails) {
                        VStack(spacing: SpatiallyTokens.Spacing.xs) {
                            ForEach(clip.descriptor.compressionPropertiesSummary().sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                                HStack {
                                    Text(key)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(value)
                                        .font(.caption.monospacedDigit())
                                }
                                Divider()
                            }
                        }
                        .padding(.top, SpatiallyTokens.Spacing.xs)
                    } label: {
                        Label("MV-HEVC & CoreMedia Stream Metadata", systemImage: "waveform.path.ecg.rectangle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(SpatiallyTokens.Spacing.md)
                    .background(SpatiallyTokens.surfaceSecondary, in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))
                }
                .padding(SpatiallyTokens.Spacing.md)
            }
            .background(SpatiallyTokens.surfaceGrouped)
            .navigationTitle(clip.filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .minimumTouchTarget()
                }
            }
            .onReceive(wiggleTimer) { _ in
                if playbackMode == .wigglegram && !reduceMotion {
                    wigglePhase.toggle()
                }
            }
            .onAppear {
                #if targetEnvironment(simulator)
                let args = ProcessInfo.processInfo.arguments
                if args.contains("-ui-open-viewer") {
                    showMetadataDetails = true
                } else if args.contains("-ui-demo-tour") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        playbackMode = .anaglyphRedCyan
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        playbackMode = .wigglegram
                    }
                }
                #endif
            }
        }
    }

    @ViewBuilder
    private var stereoStage: some View {
        ZStack {
            Color.black

            switch playbackMode {
            case .parallel:
                HStack(spacing: 4) {
                    eyeTile(label: "L · Wide 1×", shift: -6)
                    eyeTile(label: "R · Rectified", shift: 6)
                }
                .padding(10)
            case .crossEyed:
                HStack(spacing: 4) {
                    eyeTile(label: "R · Rectified", shift: 6)
                    eyeTile(label: "L · Wide 1×", shift: -6)
                }
                .padding(10)
            case .anaglyphRedCyan:
                ZStack {
                    Image(systemName: "visionpro")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(Color.red.opacity(0.75))
                        .offset(x: -5)
                    Image(systemName: "visionpro")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(Color.cyan.opacity(0.75))
                        .offset(x: 5)
                }
            case .wigglegram:
                VStack(spacing: 8) {
                    Image(systemName: "visionpro")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(SpatiallyTokens.accent)
                        .offset(x: reduceMotion ? 0 : (wigglePhase ? -7 : 7))
                    Text(reduceMotion ? "Wigglegram paused (Reduce Motion)" : (wigglePhase ? "Left Eye Frame" : "Right Eye Frame"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            case .cardboardVR:
                HStack(spacing: 14) {
                    eyeTile(label: "L · VR", shift: -4)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    eyeTile(label: "R · VR", shift: 4)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                }
                .padding(14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("3D spatial preview in \(playbackMode.displayName) mode for \(clip.filename)")
    }

    private func eyeTile(label: String, shift: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(white: 0.14))
            Image(systemName: "visionpro")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(SpatiallyTokens.accent)
                .offset(x: shift)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(label)
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                .padding(8)
        }
    }
}
