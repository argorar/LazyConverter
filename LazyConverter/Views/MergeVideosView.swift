//
//  MergeVideosView.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 22/04/26.
//

import SwiftUI
import AVFoundation
import AVKit

struct MergeVideosView: View {
    @EnvironmentObject var lang: LanguageManager
    @StateObject private var viewModel = MergeVideosViewModel()
    @State private var leftEmptyHeight: CGFloat = 0
    @State private var isDropTargeted = false

    private var surfaceBackground: Color { Color(nsColor: .textBackgroundColor).opacity(0.45) }
    private var hairlineColor: Color { Color.primary.opacity(0.08) }

    var body: some View {
        VStack(spacing: 16) {
            // Header
            HStack(spacing: 12) {
                Text(lang.t("merge.title"))
                    .font(.system(size: 18, weight: .semibold))

                if !viewModel.selectedVideoURLs.isEmpty {
                    Text("\(viewModel.selectedVideoURLs.count) · \(MergeVideosViewModel.formatDuration(viewModel.totalDuration))")
                        .font(.system(size: 12, weight: .regular))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }

                Spacer()
            }

            // Main Split: Clips + Settings (Left) | Live Preview (Right)
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 12) {
                    // Clip List
                    Group {
                        if viewModel.selectedVideoURLs.isEmpty {
                            emptyStatePlaceholder(
                                systemName: "film",
                                message: lang.t("merge.empty_state")
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if !viewModel.isProcessing {
                                    viewModel.openFileSelector()
                                }
                            }
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { newHeight in
                                leftEmptyHeight = newHeight
                            }
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 4) {
                                    ForEach(Array(viewModel.selectedVideoURLs.enumerated()), id: \.offset) { index, url in
                                        clipRow(index: index, url: url)
                                    }
                                }
                                .padding(8)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(surfaceBackground)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isDropTargeted ? Color.accentColor : hairlineColor, lineWidth: isDropTargeted ? 2 : 1)
                    )
                    .dropDestination(for: URL.self) { urls, _ in
                        guard !viewModel.isProcessing else { return false }
                        return viewModel.addVideos(urls: urls)
                    } isTargeted: { targeted in
                        isDropTargeted = targeted
                    }

                    // Music Selection
                    HStack(spacing: 8) {
                        Image(systemName: "music.note")
                            .font(.system(size: 13))
                            .frame(width: 16)
                            .foregroundColor(viewModel.selectedMusicURL != nil ? .accentColor : .secondary)

                        if let musicURL = viewModel.selectedMusicURL {
                            Text(musicURL.lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Button(action: { viewModel.clearMusic() }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isProcessing)
                        } else {
                            Text(lang.t("merge.music_optional"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            Spacer()

                            Button(action: { viewModel.openMusicSelector() }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus")
                                    Text(lang.t("merge.add_music_button"))
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.accentColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isProcessing)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(surfaceBackground)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(hairlineColor, lineWidth: 1))

                    // Quality Slider
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: "aqi.medium")
                                .font(.system(size: 13))
                                .frame(width: 16)
                                .foregroundColor(.secondary)
                            Text(lang.t("quality.title"))
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            HStack(spacing: 4) {
                                Text("\(Int(viewModel.quality))%")
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundColor(.accentColor)
                                if let estMB = viewModel.estimatedOutputSizeMB {
                                    Text(String(format: "· ~%.1f MB", estMB))
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        Slider(value: $viewModel.quality, in: 1...100, step: 1)
                            .tint(.accentColor)
                            .disabled(viewModel.isProcessing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(surfaceBackground)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(hairlineColor, lineWidth: 1))
                }
                .frame(width: 344)

                // Right Column: Live Clip Preview
                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Error / Progress Display
            if let errorMsg = viewModel.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.red)
                    Text(errorMsg)
                        .font(.system(size: 12))
                        .foregroundColor(.red)
                    Spacer()
                }
                .padding(12)
                .background(Color.red.opacity(0.1))
                .cornerRadius(8)
            }

            if viewModel.isProcessing || viewModel.progress == 100 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(viewModel.statusMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(viewModel.progress == 100 ? .green : .accentColor)
                        Spacer()
                        if viewModel.isProcessing {
                            Text("\(Int(viewModel.progress))%")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundColor(.accentColor)
                        }
                    }
                    if viewModel.isProcessing {
                        ProgressView(value: viewModel.progress, total: 100)
                            .tint(.accentColor)
                    }
                }
                .padding(12)
                .background(viewModel.progress == 100 ? Color.green.opacity(0.1) : Color.accentColor.opacity(0.1))
                .cornerRadius(8)
            }

            // Actions
            HStack(spacing: 12) {
                Button(action: { viewModel.openFileSelector() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                        Text(lang.t("merge.add_button"))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .controlColor))
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(hairlineColor, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isProcessing)

                Button(action: { viewModel.startMerge() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "film.stack")
                        Text(lang.t("merge.start_button"))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(viewModel.selectedVideoURLs.count > 1 ? Color.accentColor : Color.secondary.opacity(0.25))
                    .foregroundColor(.white)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.selectedVideoURLs.count < 2 || viewModel.isProcessing)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { viewModel.setLanguageManager(lang) }
        .onDisappear { viewModel.stopPreview() }
    }

    @ViewBuilder
    private func clipRow(index: Int, url: URL) -> some View {
        let isSelected = viewModel.selectedPreviewURL == url
        let meta = viewModel.clipMeta[url]

        HStack(spacing: 8) {
            Text("\(index + 1).")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .frame(width: 20, alignment: .leading)

            ZStack {
                if let thumb = meta?.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.primary.opacity(0.06)
                    Image(systemName: "film")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 56, height: 32)
            .cornerRadius(4)
            .clipped()

            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    if let res = meta?.resolutionText, !res.isEmpty {
                        Text(res)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    if let dur = meta?.duration, dur > 0 {
                        if meta?.resolutionText != nil && !meta!.resolutionText.isEmpty {
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary.opacity(0.5))
                        }
                        Text(MergeVideosViewModel.formatDuration(dur))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                Button(action: { viewModel.moveUp(index: index) }) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(index > 0 ? .secondary : .secondary.opacity(0.3))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .disabled(index == 0 || viewModel.isProcessing)

                Button(action: { viewModel.moveDown(index: index) }) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(index < viewModel.selectedVideoURLs.count - 1 ? .secondary : .secondary.opacity(0.3))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .disabled(index == viewModel.selectedVideoURLs.count - 1 || viewModel.isProcessing)

                Button(action: { viewModel.removeVideo(at: index) }) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundColor(.red.opacity(0.85))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isProcessing)
            }
        }
        .padding(8)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectForPreview(url)
        }
    }

    @ViewBuilder
    private var previewPane: some View {
        VStack(spacing: 0) {
            if !viewModel.selectedVideoURLs.isEmpty {
                ZStack {
                    VideoPlayer(player: viewModel.previewPlayer)
                        .background(Color.black)

                    if viewModel.isBuildingPreview {
                        VStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(lang.t("merge.status.processing"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.white)
                        }
                        .padding(10)
                        .background(Color.black.opacity(0.65))
                        .cornerRadius(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                Divider()

                HStack(spacing: 8) {
                    if let activeURL = viewModel.selectedPreviewURL,
                       let index = viewModel.selectedVideoURLs.firstIndex(of: activeURL) {
                        HStack(spacing: 4) {
                            if viewModel.selectedVideoURLs.count > 1 {
                                Text("\(index + 1)/\(viewModel.selectedVideoURLs.count):")
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundColor(.accentColor)
                            }
                            Text(activeURL.lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else if let first = viewModel.selectedVideoURLs.first {
                        Text(first.lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        if viewModel.selectedMusicURL != nil {
                            Image(systemName: "music.note")
                                .font(.system(size: 11))
                                .foregroundColor(.accentColor)
                        }

                        let activeURL = viewModel.selectedPreviewURL ?? viewModel.selectedVideoURLs.first
                        let activeMeta = activeURL.flatMap { viewModel.clipMeta[$0] }
                        let origRes = activeMeta?.resolutionText
                        let totalDur = viewModel.totalDuration
                        let durText = totalDur > 0 ? MergeVideosViewModel.formatDuration(totalDur) : ""
                        let resText = viewModel.previewResolutionText
                        let outputResText = (!resText.isEmpty && resText != origRes) ? "\(resText)" : ""
                        let details = [outputResText, durText].filter { !$0.isEmpty }.joined(separator: " · ")
                        let hasSize = (activeMeta?.fileSizeBytes ?? 0) > 0

                        if let origRes, !origRes.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "aspectratio")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                Text("\(lang.t("merge.original_res")): \(origRes)")
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)

                            if hasSize || !details.isEmpty {
                                Text("·")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary.opacity(0.5))
                            }
                        }

                        if let sizeBytes = activeMeta?.fileSizeBytes, sizeBytes > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "internaldrive")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                Text(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file))
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)

                            if !details.isEmpty {
                                Text("·")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary.opacity(0.5))
                            }
                        }

                        if !details.isEmpty {
                            Text(details)
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(12)
                .background(surfaceBackground)
            } else {
                VStack(spacing: 0) {
                    emptyStatePlaceholder(
                        systemName: "play.rectangle",
                        message: lang.t("merge.preview_empty")
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: leftEmptyHeight > 0 ? leftEmptyHeight : nil)
                    .frame(maxHeight: leftEmptyHeight > 0 ? nil : .infinity)

                    if leftEmptyHeight > 0 {
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(surfaceBackground)
            }
        }
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(hairlineColor, lineWidth: 1))
    }

    @ViewBuilder
    private func emptyStatePlaceholder(systemName: String, message: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: systemName)
                .font(.system(size: 48))
                .foregroundColor(.accentColor)
                .frame(height: 52)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .frame(minHeight: 34, alignment: .top)
            Spacer()
        }
    }
}
