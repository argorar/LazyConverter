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
import UniformTypeIdentifiers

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
    @Published var previewTargetSize: CGSize = .zero
    @Published var isBuildingPreview: Bool = false
    @Published var quality: Double = 70
    @Published var isProcessing: Bool = false
    @Published var progress: Double = 0
    @Published var statusMessage = ""
    @Published var errorMessage: String?
    @Published var errorLog: String?

    let previewPlayer = AVPlayer()
    var lang: LanguageManager?
    
    private var timeObserverToken: Any?
    private var currentPreviewGenID: UUID?
    private var assetDurations: [URL: Double] = [:]
    private var previewClipRanges: [(url: URL, start: Double, end: Double)] = []
    private var isSeekingPreview = false
    private var seekGeneration: Int = 0
    
    override init() {
        super.init()
        setupTimeObserver()
    }
    
    deinit {
        if let token = timeObserverToken {
            previewPlayer.removeTimeObserver(token)
        }
    }
    
    func setLanguageManager(_ lang: LanguageManager) {
        self.lang = lang
    }

    var totalDuration: Double {
        selectedVideoURLs.reduce(0) { $0 + duration(for: $1) }
    }

    var previewResolutionText: String {
        if previewTargetSize.width > 0 && previewTargetSize.height > 0 {
            return "\(Int(previewTargetSize.width))×\(Int(previewTargetSize.height))"
        }
        return ""
    }

    func duration(for url: URL) -> Double {
        clipMeta[url]?.duration ?? assetDurations[url] ?? 0
    }

    func startTime(for url: URL) -> Double {
        if let range = previewClipRanges.first(where: { $0.url == url }) {
            return range.start
        }
        guard let targetIndex = selectedVideoURLs.firstIndex(of: url) else { return 0 }
        var sum: Double = 0
        for i in 0..<targetIndex {
            sum += duration(for: selectedVideoURLs[i])
        }
        return sum
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = previewPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self, !self.isSeekingPreview else { return }
            let sec = time.seconds
            guard sec.isFinite && sec >= 0 else { return }
            self.updateActiveClipForCurrentTime(sec)
        }
    }

    private func updateActiveClipForCurrentTime(_ sec: Double) {
        guard !selectedVideoURLs.isEmpty else {
            selectedPreviewURL = nil
            return
        }
        if !previewClipRanges.isEmpty {
            for range in previewClipRanges {
                if sec < range.end - 0.001 {
                    if selectedPreviewURL != range.url {
                        selectedPreviewURL = range.url
                    }
                    return
                }
            }
            if let last = previewClipRanges.last?.url, selectedPreviewURL != last {
                selectedPreviewURL = last
            }
            return
        }
        var accumulated: Double = 0
        for url in selectedVideoURLs {
            let dur = duration(for: url)
            if sec < accumulated + dur - 0.001 {
                if selectedPreviewURL != url {
                    selectedPreviewURL = url
                }
                return
            }
            accumulated += dur
        }
        if let last = selectedVideoURLs.last, selectedPreviewURL != last {
            selectedPreviewURL = last
        }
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
            addVideos(urls: panel.urls)
        }
    }

    @discardableResult
    func addVideos(urls: [URL]) -> Bool {
        let validExtensions = ["mov", "mp4", "avi", "m4v", "mkv", "webm"]
        let videoURLs = urls.filter { url in
            if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
               [UTType.movie, .video, .quickTimeMovie, .mpeg4Movie, .avi].contains(where: { type.conforms(to: $0) }) {
                return true
            }
            return validExtensions.contains(url.pathExtension.lowercased())
        }
        let newURLs = videoURLs.filter { !selectedVideoURLs.contains($0) }
        guard !newURLs.isEmpty else { return false }
        selectedVideoURLs.append(contentsOf: newURLs)
        errorMessage = nil
        for url in newURLs { loadClipMeta(for: url) }
        if selectedPreviewURL == nil {
            selectedPreviewURL = selectedVideoURLs.first
        }
        updateConcatenatedPreview()
        return true
    }

    func selectForPreview(_ url: URL) {
        selectedPreviewURL = url
        let targetSec: Double
        if let range = previewClipRanges.first(where: { $0.url == url }) {
            let nudge = min(0.002, max(0, (range.end - range.start) * 0.1))
            targetSec = range.start + nudge
        } else {
            targetSec = startTime(for: url)
        }
        seekPreview(toSeconds: targetSec)
    }

    private func seekPreview(toSeconds seconds: Double) {
        seekGeneration &+= 1
        let gen = seekGeneration
        isSeekingPreview = true
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        previewPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.seekGeneration == gen else { return }
                self.isSeekingPreview = false
            }
        }
    }

    func stopPreview() {
        currentPreviewGenID = nil
        seekGeneration &+= 1
        isSeekingPreview = false
        previewClipRanges.removeAll()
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
            await MainActor.run {
                if durationSec.isFinite && durationSec > 0 {
                    self.assetDurations[url] = durationSec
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
    }
    
    func removeVideo(at index: Int) {
        guard index >= 0 && index < selectedVideoURLs.count else { return }
        let removed = selectedVideoURLs.remove(at: index)
        clipMeta.removeValue(forKey: removed)
        assetDurations.removeValue(forKey: removed)
        if selectedVideoURLs.isEmpty {
            selectedPreviewURL = nil
            stopPreview()
            previewTargetSize = .zero
        } else {
            if selectedPreviewURL == removed {
                selectedPreviewURL = selectedVideoURLs.indices.contains(index) ? selectedVideoURLs[index] : selectedVideoURLs.last
            }
            updateConcatenatedPreview()
        }
    }
    
    func moveUp(index: Int) {
        guard index > 0 && index < selectedVideoURLs.count else { return }
        selectedVideoURLs.swapAt(index, index - 1)
        updateConcatenatedPreview(preserveCurrentTime: true)
    }
    
    func moveDown(index: Int) {
        guard index >= 0 && index < selectedVideoURLs.count - 1 else { return }
        selectedVideoURLs.swapAt(index, index + 1)
        updateConcatenatedPreview(preserveCurrentTime: true)
    }
    
    func clearSelection() {
        selectedVideoURLs.removeAll()
        selectedMusicURL = nil
        selectedPreviewURL = nil
        previewTargetSize = .zero
        clipMeta.removeAll()
        assetDurations.removeAll()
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
            updateConcatenatedPreview(preserveCurrentTime: true)
        }
    }

    func clearMusic() {
        selectedMusicURL = nil
        updateConcatenatedPreview(preserveCurrentTime: true)
    }

    func updateConcatenatedPreview(seekTo: Double? = nil, preserveCurrentTime: Bool = false) {
        let urls = selectedVideoURLs
        guard !urls.isEmpty else {
            stopPreview()
            previewTargetSize = .zero
            selectedPreviewURL = nil
            return
        }

        let genID = UUID()
        currentPreviewGenID = genID
        isBuildingPreview = true

        let currentSec = previewPlayer.currentTime().seconds
        let effectiveSeekTo: Double?
        if let seekTo {
            effectiveSeekTo = seekTo
        } else if preserveCurrentTime && currentSec.isFinite && currentSec > 0 {
            effectiveSeekTo = currentSec
        } else {
            effectiveSeekTo = nil
        }

        let music = selectedMusicURL

        Task {
            let comp = AVMutableComposition()
            guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                await MainActor.run { self.isBuildingPreview = false }
                return
            }
            let aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)

            struct LoadedClip {
                let url: URL
                let asset: AVURLAsset
                let videoTrack: AVAssetTrack?
                let audioTrack: AVAssetTrack?
                let duration: CMTime
                let visualSize: CGSize
                let naturalSize: CGSize
                let preferredTransform: CGAffineTransform
            }

            var loadedClips: [LoadedClip] = []
            var maxW: CGFloat = 0
            var maxH: CGFloat = 0

            for url in urls {
                let asset = AVURLAsset(url: url)
                let dur = (try? await asset.load(.duration)) ?? .zero
                guard dur > .zero else { continue }

                let durSec = dur.seconds
                await MainActor.run {
                    self.assetDurations[url] = durSec
                }

                let vTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                let aTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                let vSrc = vTracks.first
                let aSrc = aTracks.first

                var visualSize = CGSize(width: 1920, height: 1080)
                var natSize = visualSize
                var transform: CGAffineTransform = .identity
                if let vSrc {
                    natSize = (try? await vSrc.load(.naturalSize)) ?? visualSize
                    transform = (try? await vSrc.load(.preferredTransform)) ?? .identity
                    let rect = CGRect(origin: .zero, size: natSize).applying(transform)
                    visualSize = CGSize(width: max(1.0, abs(rect.width)), height: max(1.0, abs(rect.height)))
                    maxW = max(maxW, visualSize.width)
                    maxH = max(maxH, visualSize.height)
                }

                loadedClips.append(LoadedClip(
                    url: url,
                    asset: asset,
                    videoTrack: vSrc,
                    audioTrack: aSrc,
                    duration: dur,
                    visualSize: visualSize,
                    naturalSize: natSize,
                    preferredTransform: transform
                ))
            }

            guard !loadedClips.isEmpty else {
                await MainActor.run { self.isBuildingPreview = false }
                return
            }

            if maxW <= 0 { maxW = 1920 }
            if maxH <= 0 { maxH = 1080 }

            var targetW = Int(maxW.rounded())
            var targetH = Int(maxH.rounded())
            if targetW % 2 != 0 { targetW += 1 }
            if targetH % 2 != 0 { targetH += 1 }
            let targetSize = CGSize(width: targetW, height: targetH)

            var cursor = CMTime.zero
            var instructions: [AVMutableVideoCompositionInstruction] = []
            var builtRanges: [(url: URL, start: Double, end: Double)] = []

            for clip in loadedClips {
                let startSec = cursor.seconds
                let timeRange = CMTimeRange(start: .zero, duration: clip.duration)
                let insertRange = CMTimeRange(start: cursor, duration: clip.duration)

                if let vSrc = clip.videoTrack {
                    try? vTrack.insertTimeRange(timeRange, of: vSrc, at: cursor)

                    let instruction = AVMutableVideoCompositionInstruction()
                    instruction.timeRange = insertRange
                    let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)

                    let scale = min(targetSize.width / clip.visualSize.width, targetSize.height / clip.visualSize.height)
                    let scaledW = clip.visualSize.width * scale
                    let scaledH = clip.visualSize.height * scale
                    let natRect = CGRect(origin: .zero, size: clip.naturalSize).applying(clip.preferredTransform)
                    let tx = (targetSize.width - scaledW) / 2.0 - (natRect.minX * scale)
                    let ty = (targetSize.height - scaledH) / 2.0 - (natRect.minY * scale)

                    let finalTransform = clip.preferredTransform
                        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                        .concatenating(CGAffineTransform(translationX: tx, y: ty))

                    layerInstruction.setTransform(finalTransform, at: cursor)
                    instruction.layerInstructions = [layerInstruction]
                    instructions.append(instruction)
                }

                if let aSrc = clip.audioTrack, let aTrack {
                    try? aTrack.insertTimeRange(timeRange, of: aSrc, at: cursor)
                } else if let aTrack {
                    aTrack.insertEmptyTimeRange(insertRange)
                }

                cursor = cursor + clip.duration
                builtRanges.append((url: clip.url, start: startSec, end: cursor.seconds))
            }

            if let music {
                let musicAsset = AVURLAsset(url: music)
                let musicAudioTracks = (try? await musicAsset.loadTracks(withMediaType: .audio)) ?? []
                if let musicAudio = musicAudioTracks.first {
                    let musicDur = (try? await musicAsset.load(.duration)) ?? .zero
                    if musicDur > .zero {
                        let musicCompTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                        var musicCursor = CMTime.zero
                        let total = cursor
                        while musicCursor < total {
                            let chunkDur = min(musicDur, total - musicCursor)
                            let chunkRange = CMTimeRange(start: .zero, duration: chunkDur)
                            try? musicCompTrack?.insertTimeRange(chunkRange, of: musicAudio, at: musicCursor)
                            musicCursor = musicCursor + chunkDur
                        }
                    }
                }
            }

            let videoComp: AVMutableVideoComposition?
            if !instructions.isEmpty {
                let vc = AVMutableVideoComposition()
                vc.renderSize = targetSize
                vc.frameDuration = CMTime(value: 1, timescale: 30)
                vc.instructions = instructions
                videoComp = vc
            } else {
                videoComp = nil
            }

            await MainActor.run { [weak self] in
                guard let self, self.currentPreviewGenID == genID else { return }
                self.isBuildingPreview = false
                self.previewTargetSize = targetSize
                self.previewClipRanges = builtRanges
                self.isSeekingPreview = false

                let playerItem = AVPlayerItem(asset: comp)
                if let videoComp {
                    playerItem.videoComposition = videoComp
                }

                let wasPlaying = self.previewPlayer.rate > 0.01
                self.previewPlayer.replaceCurrentItem(with: playerItem)

                if let seekTarget = effectiveSeekTo {
                    self.seekPreview(toSeconds: min(seekTarget, cursor.seconds))
                }

                if wasPlaying {
                    self.previewPlayer.play()
                }

                if self.selectedPreviewURL == nil || !urls.contains(self.selectedPreviewURL!) {
                    self.selectedPreviewURL = urls.first
                }
            }
        }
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
