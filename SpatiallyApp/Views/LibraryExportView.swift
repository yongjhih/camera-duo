import SpatiallyCore
import SwiftUI

/// Spatialify-inspired Native iOS Spatial Clip Browser, Local 3D Viewer & Batch 3D Converter.
/// Supports custom Save Destination, multi-select batch conversion to Full/Half SBS or Over-Under MP4,
/// and built-in on-phone 3D viewing (Parallel, Cross-Eyed, Anaglyph, Wigglegram, Cardboard).
struct LibraryExportView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.colorScheme) private var colorScheme
    let onSwitchToCapture: () -> Void

    @State private var selectedExportFormat: StereoExportFormat = .sideBySideFull
    @State private var swapEyes = false
    @State private var isBatchSelecting = false
    @State private var viewedClip: RecordedSpatialClip?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Export Layout", selection: $selectedExportFormat) {
                        ForEach(StereoExportFormat.allCases) { format in
                            Text(format.displayName).tag(format)
                        }
                    }

                    Picker("Save Destination", selection: $viewModel.viewfinderTools.saveDestination) {
                        ForEach(SaveDestination.allCases) { dest in
                            Text(dest.displayName).tag(dest)
                        }
                    }

                    Toggle("Swap Left / Right Eyes", isOn: $swapEyes)
                } header: {
                    Text("3D Conversion & Destination")
                } footer: {
                    Text("Convert Apple MV-HEVC clips into Full/Half Side-by-Side or Over-Under MP4 for Meta Quest and YouTube 3D, or route recordings directly to Photos / USB-C external storage.")
                }

                Section("Recorded Clips (\(viewModel.recordedClips.count))") {
                    if viewModel.recordedClips.isEmpty {
                        ContentUnavailableView {
                            Label("No Spatial Clips Yet", systemImage: "visionpro")
                        } description: {
                            Text("Record a 4K HDR or 1080p 60fps spatial video in Capture to preview in 3D or batch-export to SBS / Over-Under.")
                        } actions: {
                            Button("Open Capture Studio") {
                                onSwitchToCapture()
                            }
                            .liquidGlassButtonStyle(prominent: true)
                            .minimumTouchTarget()
                        }
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(viewModel.recordedClips) { clip in
                            clipRow(clip)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Spatial Library")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if !viewModel.recordedClips.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(isBatchSelecting ? "Done" : "Select") {
                            isBatchSelecting.toggle()
                            if !isBatchSelecting {
                                viewModel.selectedClipIDs.removeAll()
                            }
                        }
                        .minimumTouchTarget()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isBatchSelecting && !viewModel.selectedClipIDs.isEmpty {
                    batchActionBar
                }
            }
            .sheet(item: $viewedClip) { clip in
                Spatial3DViewerSheet(clip: clip)
            }
            .onAppear {
                #if targetEnvironment(simulator)
                let args = ProcessInfo.processInfo.arguments
                if args.contains("-ui-open-viewer"), let first = viewModel.recordedClips.first {
                    viewedClip = first
                } else if args.contains("-ui-demo-tour"), let first = viewModel.recordedClips.first {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        viewedClip = first
                        try? await Task.sleep(nanoseconds: 2_700_000_000)
                        viewedClip = nil
                    }
                }
                #endif
            }
        }
    }

    private var batchActionBar: some View {
        HStack(spacing: SpatiallyTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(viewModel.selectedClipIDs.count) Selected")
                    .font(.subheadline.weight(.semibold))
                Text(viewModel.batchExportProgress ?? selectedExportFormat.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                viewModel.batchExportSelectedClips(format: selectedExportFormat, swapEyes: swapEyes)
            } label: {
                Label("Batch Convert", systemImage: "square.stack.3d.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: 32)
            }
            .liquidGlassButtonStyle(prominent: true)
            .disabled(viewModel.isExporting)
            .minimumTouchTarget()
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, SpatiallyTokens.Spacing.sm)
        .liquidGlassPanel()
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.bottom, SpatiallyTokens.Spacing.xs)
    }

    private func clipRow(_ clip: RecordedSpatialClip) -> some View {
        let isSelected = viewModel.selectedClipIDs.contains(clip.id)
        return HStack(alignment: .top, spacing: SpatiallyTokens.Spacing.sm) {
            if isBatchSelecting {
                Button {
                    viewModel.toggleClipSelection(clip.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? SpatiallyTokens.accent : .secondary)
                        .minimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "Deselect \(clip.filename)" : "Select \(clip.filename)")
            }

            VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(clip.filename)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(clip.profile.route.shortLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SpatiallyTokens.accent)
                }

                HStack(spacing: SpatiallyTokens.Spacing.xs) {
                    Text(clip.profile.name)
                    Text("·")
                        .accessibilityHidden(true)
                    Text(clip.profile.hdrMode.label)
                    if clip.durationSeconds > 0 {
                        Text("·")
                            .accessibilityHidden(true)
                        Text(formatDuration(clip.durationSeconds))
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if !isBatchSelecting {
                    HStack(spacing: SpatiallyTokens.Spacing.xs) {
                        Button {
                            viewedClip = clip
                        } label: {
                            Label("3D View", systemImage: "eyeglasses")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minHeight: 30)
                        }
                        .liquidGlassButtonStyle(prominent: false)
                        .minimumTouchTarget()
                        .accessibilityHint("Opens local Parallel, Cross-Eyed, Anaglyph, and Wigglegram 3D viewer")

                        Button {
                            viewModel.exportClip(clip, format: selectedExportFormat, swapEyes: swapEyes)
                        } label: {
                            Label("Export 3D", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minHeight: 30)
                        }
                        .liquidGlassButtonStyle(prominent: true)
                        .disabled(viewModel.isExporting)
                        .minimumTouchTarget()
                        .accessibilityHint("Exports clip as \(selectedExportFormat.displayName)")

                        Spacer(minLength: 4)

                        Button {
                            viewModel.saveClipToPhotos(clip)
                        } label: {
                            Image(systemName: "photo.on.rectangle")
                                .font(.body)
                                .minimumTouchTarget()
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Save \(clip.filename) to Photos for Vision Pro sync")
                    }
                }
            }
        }
        .padding(.vertical, SpatiallyTokens.Spacing.xxs)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
