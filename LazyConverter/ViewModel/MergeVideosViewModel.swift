//
//  MergeVideosViewModel.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 22/04/26
//

import Combine
import AVFoundation
import AppKit
import SwiftUI

struct MergeClipMeta {
    let thumbnail: NSImage?
    let duration: Double
    let resolutionText: String
    let fileSizeBytes: Int64
    let hasAudio: Bool
}

class MergeVideosViewModel: NSObject, ObservableObject {
    @AppStorage("selectedOutputDirectory") private var storedOutputDirectory: String = OutputDirectory.downloads.rawValue
    
    @Published var selectedVideoURLs: [URL] = []
    @Published var selectedMusicURL: URL? = nil
    @Published var selectedPreviewURL: URL? = nil
    @Published var clipMeta: [URL: MergeClipMeta] = [:]
    @Published var quality: Double = 70
    @Published var isProcessing: Bool = false
    @Published var progress: Double = 0
    @Published var statusMessage = ""
    @Published var errorMessage: String?
    @Published var errorLog: String?

    let previewPlayer = AVPlayer()
    var lang: LanguageManager?
    
    func setLanguageManager(_ lang: LanguageManager) {
        self.lang = lang
    }

    var totalDuration: Double {
        selectedVideoURLs.reduce(0) { $0 + (clipMeta[$1]?.duration ?? 0) }
    }

    var estimatedOutputSizeMB: Double? {
        guard !selectedVideoURLs.isEmpty else { return nil }
        let metas = selectedVideoURLs.compactMap { clipMeta[$0] }
        guard metas.count == selectedVideoURLs.count,
              metas.allSatisfy({ $0.duration > 0 && $0.fileSizeBytes > 0 }) else { return nil }
        let totalBytes = metas.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        let includeAudio = metas.contains { $0.hasAudio }
        let outputHasAudio = includeAudio || selectedMusicURL != nil
        guard let videoKbps = FFmpegConverter.mergeTargetVideoKbps(
            totalInputBytes: totalBytes,
            totalDuration: totalDuration,
            includeAudio: includeAudio,
            quality: Int(quality)
        ) else { return nil }
        let audioKbps = outputHasAudio ? 192.0 : 0.0
        return ((Double(videoKbps) + audioKbps) * totalDuration) / 8192.0
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
    
    func openFileSelector() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.movie, .video, .quickTimeMovie, .mpeg4Movie, .avi]
        
        if panel.runModal() == .OK {
            let newURLs = panel.urls.filter { !self.selectedVideoURLs.contains($0) }
            self.selectedVideoURLs.append(contentsOf: newURLs)
            self.errorMessage = nil
            for url in newURLs { loadClipMeta(for: url) }
            if selectedPreviewURL == nil, let first = newURLs.first {
                selectForPreview(first)
            }
        }
    }

    func selectForPreview(_ url: URL) {
        guard selectedPreviewURL != url else { return }
        selectedPreviewURL = url
        previewPlayer.pause()
        previewPlayer.replaceCurrentItem(with: AVPlayerItem(url: url))
    }

    func stopPreview() {
        previewPlayer.pause()
        previewPlayer.replaceCurrentItem(with: nil)
    }

    private func loadClipMeta(for url: URL) {
        guard clipMeta[url] == nil else { return }
        Task {
            let asset = AVURLAsset(url: url)
            let durationSec = (try? await asset.load(.duration).seconds) ?? 0
            let fileSizeBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            let hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
            var resText = ""
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (naturalSize, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let size = naturalSize.applying(transform)
                let w = Int(abs(size.width).rounded())
                let h = Int(abs(size.height).rounded())
                if w > 0 && h > 0 { resText = "\(w)×\(h)" }
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 192, height: 108)
            let thumb: NSImage? = (try? await generator.image(at: .zero).image).map {
                NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
            }
            self.clipMeta[url] = MergeClipMeta(
                thumbnail: thumb,
                duration: durationSec.isFinite ? durationSec : 0,
                resolutionText: resText,
                fileSizeBytes: fileSizeBytes,
                hasAudio: hasAudio
            )
        }
    }
    
    func removeVideo(at index: Int) {
        guard index >= 0 && index < selectedVideoURLs.count else { return }
        let removed = selectedVideoURLs.remove(at: index)
        clipMeta.removeValue(forKey: removed)
        if selectedPreviewURL == removed {
            if let next = selectedVideoURLs.indices.contains(index) ? selectedVideoURLs[index] : selectedVideoURLs.last {
                selectForPreview(next)
            } else {
                selectedPreviewURL = nil
                stopPreview()
            }
        }
    }
    
    func moveUp(index: Int) {
        guard index > 0 && index < selectedVideoURLs.count else { return }
        selectedVideoURLs.swapAt(index, index - 1)
    }
    
    func moveDown(index: Int) {
        guard index >= 0 && index < selectedVideoURLs.count - 1 else { return }
        selectedVideoURLs.swapAt(index, index + 1)
    }
    
    func clearSelection() {
        selectedVideoURLs.removeAll()
        selectedMusicURL = nil
        selectedPreviewURL = nil
        clipMeta.removeAll()
        stopPreview()
        errorMessage = nil
        errorLog = nil
        progress = 0
        statusMessage = ""
        isProcessing = false
    }

    func openMusicSelector() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio]

        if panel.runModal() == .OK {
            self.selectedMusicURL = panel.url
        }
    }

    func clearMusic() {
        selectedMusicURL = nil
    }
    
    func startMerge() {
        guard selectedVideoURLs.count > 1 else {
            errorMessage = lang?.t("merge.error.not_enough_videos") ?? "Please select at least 2 videos to merge."
            return
        }
        
        isProcessing = true
        progress = 0
        statusMessage = lang?.t("merge.status.starting") ?? "Preparing to merge videos..."
        errorMessage = nil
        errorLog = nil
        
        let outputDir = OutputDirectory(rawValue: storedOutputDirectory)?.resolveURL() ?? OutputDirectory.downloads.resolveURL()
        
        // Generar un nombre de archivo uniendo los primeros dos y un timestamp
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = dateFormatter.string(from: Date())
        let defaultName = "MergedVideo_\(timestamp).mp4"
        let outputURL = outputDir.appendingPathComponent(defaultName)
        
        FFmpegConverter.shared.mergeVideos(
            urls: selectedVideoURLs,
            musicURL: selectedMusicURL,
            quality: Int(quality),
            outputURL: outputURL,
            progressCallback: { [weak self] currentProgress in
                DispatchQueue.main.async {
                    self?.progress = currentProgress
                    self?.statusMessage = self?.lang?.t("merge.status.processing") ?? "Merging videos..."
                }
            },
            completionCallback: { [weak self] result in
                DispatchQueue.main.async {
                    self?.isProcessing = false
                    switch result {
                    case .success(let url):
                        self?.progress = 100
                        self?.statusMessage = (self?.lang?.t("merge.status.success") ?? "Merged successfully!") + " (\(url.lastPathComponent))"
                    case .failure(let error):
                        self?.progress = 0
                        self?.errorMessage = self?.lang?.t("merge.error.failed") ?? "Merge failed."
                        self?.errorLog = error.localizedDescription
                    }
                }
            }
        )
    }
}
