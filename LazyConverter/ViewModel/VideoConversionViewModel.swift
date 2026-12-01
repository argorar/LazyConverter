//
//  VideoConversionViewModel.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 23/12/25.
//

import Combine
import AVFoundation
import AppKit
import SwiftUI
import Foundation

class VideoConversionViewModel: NSObject, ObservableObject {
    @AppStorage("selectedOutputDirectory") private var storedOutputDirectory: String = OutputDirectory.downloads.rawValue
    @AppStorage("rifeExecutablePath") var rifeExecutablePath: String = ""
    
    @Published var selectedFileName: String?
    @Published var selectedFormat: VideoFormat = .mp4
    @Published var selectedResolution: VideoResolution = .original
    @Published var quality: Double = 25
    @Published var maxOutputSizeMBInput: String = ""
    @Published var useGPU: Bool = false
    @Published var isProcessing: Bool = false
    @Published var progress: Double = 0
    @Published var statusMessage = ""
    @Published var errorMessage: String?
    @Published var errorLog: String?
    @Published var speedPercent: Double = 100.0 // 0.0 - 200.0
    @Published var dynamicSpeedEnabled: Bool = false {
        didSet {
            guard dynamicSpeedEnabled else { return }
            ensureDynamicSpeedBoundaryPoints()
        }
    }
    @Published private(set) var dynamicSpeedPoints: [SpeedMapPoint] = []
    @Published var videoInfo: VideoInfo?
    @Published var cropEnabled: Bool = false {
        didSet {
            if !cropEnabled {
                cropTrackerEnabled = false
                cropDynamicEnabled = false
            }
        }
    }
    @Published var cropDynamicEnabled: Bool = false {
        didSet {
            if cropDynamicEnabled == false {
                cropDynamicKeyframes.removeAll()
                dynamicStartFrameIndex = nil
                dynamicAutoEndFrameIndex = nil
                cropTrackerEnabled = false
                hasTrackedCrop = false
                cropDynamicLockedAspectRatio = nil
            } else {
                captureDynamicCropAspectRatioIfNeeded()
                ensureStartDynamicKeyframe()
            }
        }
    }
    @Published var cropTrackerEnabled: Bool = false {
        didSet {
            if cropTrackerEnabled {
                cropDynamicEnabled = true
            } else {
                hasTrackedCrop = false
                if isTrackingCrop {
                    activeTrackerJobID = nil
                    isTrackingCrop = false
                }
            }
        }
    }
    @Published var isTrackingCrop: Bool = false
    @Published var hasTrackedCrop: Bool = false
    @Published var isDraggingCrop: Bool = false
    @Published private(set) var cropDynamicKeyframes: [Int: CropDynamicKeyframe] = [:]
    @Published private(set) var cropDynamicLockedAspectRatio: CGFloat?
    @Published var cropRect: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) // valores en 0–1
    @Published var cropAspectRatio: CropAspectRatioOption = .free {
        didSet {
            applyCropAspectRatio(cropAspectRatio)
        }
    }
    
    var effectiveLockedNormalizedAspectRatio: CGFloat? {
        guard let targetRatio = cropAspectRatio.ratio else { return nil }
        guard let size = videoInfo?.videoSize, size.width > 0, size.height > 0 else { return nil }
        return targetRatio * (CGFloat(size.height) / CGFloat(size.width))
    }
    
    private func applyCropAspectRatio(_ option: CropAspectRatioOption) {
        guard let targetRatio = option.ratio else { return }
        guard let size = videoInfo?.videoSize, size.width > 0, size.height > 0 else { return }
        
        let center = CGPoint(x: cropRect.midX, y: cropRect.midY)
        var pixelW = cropRect.width * CGFloat(size.width)
        var pixelH = cropRect.height * CGFloat(size.height)
        
        if pixelW / pixelH > targetRatio {
            pixelW = pixelH * targetRatio
        } else {
            pixelH = pixelW / targetRatio
        }
        
        var newNormW = pixelW / CGFloat(size.width)
        var newNormH = pixelH / CGFloat(size.height)
        let normAspect = targetRatio * (CGFloat(size.height) / CGFloat(size.width))
        
        if newNormW > 1.0 {
            newNormW = 1.0
            newNormH = newNormW / normAspect
        }
        if newNormH > 1.0 {
            newNormH = 1.0
            newNormW = newNormH * normAspect
        }
        
        var newX = center.x - newNormW / 2
        var newY = center.y - newNormH / 2
        
        if newX < 0 { newX = 0 }
        if newY < 0 { newY = 0 }
        if newX + newNormW > 1 { newX = 1 - newNormW; if newX < 0 { newX = 0 } }
        if newY + newNormH > 1 { newY = 1 - newNormH; if newY < 0 { newY = 0 } }
        
        cropRect = CGRect(x: newX, y: newY, width: newNormW, height: newNormH)
    }
    @Published var cropTrackerPivot: CGPoint = CropTrackerTarget.defaultPivot {
        didSet { hasTrackedCrop = false }
    }
    @Published var cropTrackerScale: CGFloat = CropTrackerTarget.defaultScale {
        didSet { hasTrackedCrop = false }
    }
    @Published var stabilizationEnabled: Bool = false
    @Published var stabilizationLevel: VideoStabilizationLevel = .medium
    @Published var loopEnabled: Bool = false
    @Published var reverseEnabled: Bool = false
    @Published var liveCurrentTime: Double = 0
    @Published var trimSegments: [TrimSegment] = [] {
        didSet {
            if cropDynamicEnabled {
                ensureStartDynamicKeyframe()
            }
            if colorAdjustments.regionEnabled && colorAdjustments.regionDynamicEnabled {
                ensureStartColorRegionDynamicKeyframe()
            }
            if dynamicSpeedEnabled {
                ensureDynamicSpeedBoundaryPoints()
            }
        }
    }
    @Published var activeTrimSegmentID: UUID? = nil
    @Published var showUpdateDialog = false
    @Published var latestDownloadURL: String? = nil
    @Published var hasUpdateAvailable = false
    @Published var colorAdjustments = ColorAdjustments.default {
        didSet {
            if oldValue.regionEnabled && !colorAdjustments.regionEnabled {
                colorRegionTrackerEnabled = false
                if colorAdjustments.regionDynamicEnabled {
                    colorAdjustments.regionDynamicEnabled = false
                }
            }
            if oldValue.regionDynamicEnabled != colorAdjustments.regionDynamicEnabled {
                if !colorAdjustments.regionDynamicEnabled {
                    colorRegionDynamicKeyframes.removeAll()
                    colorRegionStartFrameIndex = nil
                    colorRegionAutoEndFrameIndex = nil
                    colorRegionTrackerEnabled = false
                    hasTrackedColorRegion = false
                    colorRegionLockedAspectRatio = nil
                    if !colorAdjustments.regionDynamicKeyframes.isEmpty {
                        colorAdjustments.regionDynamicKeyframes = []
                    }
                } else {
                    captureDynamicColorRegionAspectRatioIfNeeded()
                    ensureStartColorRegionDynamicKeyframe()
                }
            }
        }
    }
    @Published var isColorRegionOverlayVisible: Bool = true
    @Published var colorRegionTrackerEnabled: Bool = false {
        didSet {
            if colorRegionTrackerEnabled {
                colorAdjustments.regionDynamicEnabled = true
            } else {
                hasTrackedColorRegion = false
                if isTrackingColorRegion {
                    activeColorRegionTrackerJobID = nil
                    isTrackingColorRegion = false
                }
            }
        }
    }
    @Published var isTrackingColorRegion: Bool = false
    @Published var hasTrackedColorRegion: Bool = false
    @Published var isDraggingColorRegion: Bool = false
    @Published private(set) var colorRegionDynamicKeyframes: [Int: CropDynamicKeyframe] = [:] {
        didSet {
            let sorted = colorRegionDynamicKeyframes.values.sorted { $0.time < $1.time }
            if colorAdjustments.regionDynamicKeyframes != sorted {
                colorAdjustments.regionDynamicKeyframes = sorted
            }
        }
    }
    @Published private(set) var colorRegionLockedAspectRatio: CGFloat?
    @Published var colorRegionTrackerPivot: CGPoint = CropTrackerTarget.defaultPivot {
        didSet { hasTrackedColorRegion = false }
    }
    @Published var colorRegionTrackerScale: CGFloat = CropTrackerTarget.defaultScale {
        didSet { hasTrackedColorRegion = false }
    }
    private var colorRegionStartFrameIndex: Int?
    private var colorRegionAutoEndFrameIndex: Int?
    private var activeColorRegionTrackerJobID: UUID?
    @Published var queueManager = QueueManager()
    @Published var showQueueWindow = false
    @Published var showMergeWindow = false
    @Published var superCompression: Bool = false {
        didSet {
            if superCompression {
                dynamicSpeedEnabled = false
                stabilizationEnabled = false
                colorAdjustments = ColorAdjustments.default
            }
        }
    }
    @Published var superCompressionGPU: Bool = false
    @Published var frameRateSettings = FrameRateSettings()
    @Published var denoiseLevel: DenoiseLevel = .off

    @Published var watermarkConfig = WatermarkConfig()
    @Published var showWatermarkSheet = false
    @Published var outputDirectory: OutputDirectory = .downloads
    @Published var isYtDlpInstalled: Bool = false
    @Published var ytDlpURLInput: String = "" {
        didSet {
            guard ytDlpURLInput != oldValue else { return }
            isYtDlpFragmentSelectorVisible = false
            isLoadingYtDlpDuration = false
            ytDlpVideoDuration = nil
            ytDlpDurationURL = nil
            ytDlpPreviewURL = nil
        }
    }
    @Published var isYtDlpDownloading: Bool = false
    @Published var ytDlpDownloadProgress: Double = 0.0
    @Published var ytDlpDownloadedFileURL: URL?
    @Published var ytDlpErrorMessage: String?
    @Published var ytDlpErrorLog: String?
    @Published var isYtDlpFragmentSelectorVisible = false
    @Published var isLoadingYtDlpDuration = false
    @Published private(set) var ytDlpVideoDuration: Double?
    @Published var ytDlpFragmentStartText = "00:00:00"
    @Published var ytDlpFragmentEndText = "00:01:00"
    @Published var ytDlpPreviewURL: URL?
    private var ytDlpDurationURL: String?
    private var activeYtDlpDownloadID: UUID?
    private var dynamicStartFrameIndex: Int?
    private var dynamicAutoEndFrameIndex: Int?
    private var activeTrackerJobID: UUID?
    
    @Published var selectedFileURL: URL? {
        didSet {
            if selectedFileURL != nil {
                errorMessage = nil
            }
        }
    }

    var lang: LanguageManager?
    override init() {
        super.init()
        outputDirectory = OutputDirectory(rawValue: storedOutputDirectory) ?? .downloads
        checkYtDlpAvailability()
    }
    
    var brightness: Binding<Double> {
        Binding(
            get: { self.colorAdjustments.brightness },
            set: { self.colorAdjustments.brightness = $0 }
        )
    }

    var contrast: Binding<Double> {
        Binding(
            get: { self.colorAdjustments.contrast },
            set: { self.colorAdjustments.contrast = $0 }
        )
    }

    var gamma: Binding<Double> {
        Binding(
            get: { self.colorAdjustments.gamma },
            set: { self.colorAdjustments.gamma = $0 }
        )
    }

    var saturation: Binding<Double> {
        Binding(
            get: { self.colorAdjustments.saturation },
            set: { self.colorAdjustments.saturation = $0 }
        )
    }
    
    func resetColorAdjustments() {
        colorAdjustments = .default
        isColorRegionOverlayVisible = true
        colorRegionTrackerEnabled = false
        hasTrackedColorRegion = false
        isTrackingColorRegion = false
        activeColorRegionTrackerJobID = nil
        colorRegionDynamicKeyframes.removeAll()
        colorRegionStartFrameIndex = nil
        colorRegionAutoEndFrameIndex = nil
        colorRegionLockedAspectRatio = nil
        colorRegionTrackerPivot = CropTrackerTarget.defaultPivot
        colorRegionTrackerScale = CropTrackerTarget.defaultScale
    }

    func resetWatermark() {
        watermarkConfig = .default
    }
    
    func resetCrop() {
        cropRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        cropTrackerPivot = CropTrackerTarget.defaultPivot
        cropTrackerScale = CropTrackerTarget.defaultScale
        cropTrackerEnabled = false
        hasTrackedCrop = false
        cropDynamicKeyframes.removeAll()
        dynamicStartFrameIndex = nil
        dynamicAutoEndFrameIndex = nil
        isTrackingCrop = false
        activeTrackerJobID = nil
    }

    func resetYtDlp() {
        if isYtDlpDownloading {
            activeYtDlpDownloadID = nil
            YtDlpService.shared.cancelDownload()
            isYtDlpDownloading = false
        }
        ytDlpURLInput = ""
        ytDlpDownloadProgress = 0.0
        ytDlpDownloadedFileURL = nil
        ytDlpErrorMessage = nil
        ytDlpErrorLog = nil
        isYtDlpFragmentSelectorVisible = false
        isLoadingYtDlpDuration = false
        ytDlpVideoDuration = nil
        ytDlpDurationURL = nil
        ytDlpFragmentStartText = "00:00:00"
        ytDlpFragmentEndText = "00:01:00"
        ytDlpPreviewURL = nil
    }
    
    func addCurrentVideoToQueue() {
        guard let url = selectedFileURL else { return }
        
        let settings = ConversionSettings(
            format: selectedFormat,
            resolution: selectedResolution,
            quality: Int(quality),
            speedPercent: speedPercent,
            maxOutputSizeMB: maxOutputSizeMB,
            useGPU: useGPU,
            loopEnabled: loopEnabled,
            reverseEnabled: reverseEnabled,
            superCompression: superCompression,
            superCompressionGPU: superCompressionGPU,
            outputDirectory: outputDirectory,
            trimStart: trimSegments.map { $0.start }.min(),
            trimEnd: trimSegments.map { $0.end }.max(),
            cropEnabled: cropEnabled,
            cropRect: cropEnabled ? cropRect : nil,
            colorAdjustments: colorAdjustments,
            frameRateSettings: frameRateSettings,
            watermarkConfig: watermarkConfig.isEnabled ? watermarkConfig : nil,
            rifeExecutablePath: rifeExecutablePath.isEmpty ? nil : rifeExecutablePath, denoiseLevel: denoiseLevel
        )
        
        queueManager.addToQueue(url: url, settings: settings)
    }
    
    func setLanguageManager(_ lang: LanguageManager) {
        self.lang = lang
    }
    
    private var clearStatusTask: DispatchWorkItem?
    
    var canConvert: Bool {
        selectedFileURL != nil && !isProcessing
    }

    func selectFile(url: URL) {
        selectedFileURL = url
        selectedFileName = url.lastPathComponent
        errorMessage = nil
        dynamicSpeedEnabled = false
        dynamicSpeedPoints.removeAll()
        cropTrackerPivot = CropTrackerTarget.defaultPivot
        cropTrackerScale = CropTrackerTarget.defaultScale
        cropDynamicKeyframes.removeAll()
        dynamicStartFrameIndex = nil
        dynamicAutoEndFrameIndex = nil
        isTrackingCrop = false
        hasTrackedCrop = false
        activeTrackerJobID = nil
        colorRegionTrackerPivot = CropTrackerTarget.defaultPivot
        colorRegionTrackerScale = CropTrackerTarget.defaultScale
        colorRegionDynamicKeyframes.removeAll()
        colorRegionStartFrameIndex = nil
        colorRegionAutoEndFrameIndex = nil
        isTrackingColorRegion = false
        hasTrackedColorRegion = false
        activeColorRegionTrackerJobID = nil
        watermarkConfig = .default
    }
    
    func selectRifeExecutable() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = lang?.t("advanced.rife.select") ?? "Select rife-ncnn-vulkan executable"
        
        if panel.runModal() == .OK, let url = panel.url {
            rifeExecutablePath = url.path
        }
    }
    
    func clearSelection() {
        selectedFileURL = nil
        selectedFileName = nil
        videoInfo = nil
        liveCurrentTime = 0
        trimSegments.removeAll()
        activeTrimSegmentID = nil
        speedPercent = 100.0
        maxOutputSizeMBInput = ""
        dynamicSpeedEnabled = false
        dynamicSpeedPoints.removeAll()
        progress = 0
        statusMessage = ""
        errorMessage = nil
        errorLog = nil
        isProcessing = false
        cropEnabled = false
        cropDynamicEnabled = false
        cropTrackerEnabled = false
        hasTrackedCrop = false
        cropTrackerPivot = CropTrackerTarget.defaultPivot
        cropTrackerScale = CropTrackerTarget.defaultScale
        cropDynamicKeyframes.removeAll()
        dynamicStartFrameIndex = nil
        dynamicAutoEndFrameIndex = nil
        loopEnabled = false
        reverseEnabled = false
        stabilizationEnabled = false
        stabilizationLevel = .medium
        isTrackingCrop = false
        activeTrackerJobID = nil
        resetColorAdjustments()
        resetWatermark()
        superCompression = false
        frameRateSettings = .default
        resetYtDlp()
    }

    func checkYtDlpAvailability() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let installed = YtDlpService.shared.isInstalled()
            DispatchQueue.main.async {
                self?.isYtDlpInstalled = installed
            }
        }
    }

    func startYtDlpDownload() {
        let input = ytDlpURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            ytDlpErrorMessage = lang?.t("ytdlp.error.empty") ?? "Enter a video URL"
            return
        }

        let downloadID = UUID()
        activeYtDlpDownloadID = downloadID
        isYtDlpDownloading = true
        ytDlpDownloadProgress = 0
        ytDlpDownloadedFileURL = nil
        ytDlpErrorMessage = nil
        ytDlpErrorLog = nil

        YtDlpService.shared.download(
            videoURLString: input,
            progress: { [weak self] progress in
                guard let self, self.activeYtDlpDownloadID == downloadID else { return }
                self.ytDlpDownloadProgress = progress
            },
            completion: { [weak self] result in
                guard let self, self.activeYtDlpDownloadID == downloadID else { return }
                self.activeYtDlpDownloadID = nil
                self.isYtDlpDownloading = false
                switch result {
                case .success(let fileURL):
                    self.ytDlpDownloadProgress = 100
                    self.ytDlpDownloadedFileURL = fileURL
                    self.ytDlpErrorLog = nil
                case .failure(let error):
                    self.ytDlpErrorMessage = error.localizedDescription
                    self.ytDlpErrorLog = YtDlpService.shared.lastErrorLog
                }
            }
        )
    }

    var isYouTubeURLInput: Bool {
        YtDlpService.shared.isYouTubeURL(ytDlpURLInput.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var ytDlpFragmentRange: ClosedRange<Double>? {
        guard let start = seconds(from: ytDlpFragmentStartText),
              let end = seconds(from: ytDlpFragmentEndText),
              end > start else { return nil }
        return start...end
    }

    func showYtDlpFragmentSelector() {
        guard isYouTubeURLInput else { return }
        isYtDlpFragmentSelectorVisible = true
        loadYtDlpDurationIfNeeded()
    }

    func setYtDlpFragment(start: Double, end: Double) {
        ytDlpFragmentStartText = formattedTime(start)
        ytDlpFragmentEndText = formattedTime(end)
    }

    func startYtDlpFragmentDownload() {
        guard let section = ytDlpFragmentRange else {
            ytDlpErrorMessage = lang?.t("ytdlp.fragment.invalid") ?? "Choose a valid start and end time"
            return
        }
        if let duration = ytDlpVideoDuration, section.upperBound > duration {
            ytDlpErrorMessage = lang?.t("ytdlp.fragment.out_of_range") ?? "The selected end time is outside the video"
            return
        }

        let downloadID = UUID()
        activeYtDlpDownloadID = downloadID
        let input = ytDlpURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        isYtDlpDownloading = true
        ytDlpDownloadProgress = 0
        ytDlpDownloadedFileURL = nil
        ytDlpErrorMessage = nil
        ytDlpErrorLog = nil

        YtDlpService.shared.download(
            videoURLString: input,
            section: section,
            progress: { [weak self] progress in
                guard let self, self.activeYtDlpDownloadID == downloadID else { return }
                self.ytDlpDownloadProgress = progress
            },
            completion: { [weak self] result in
                guard let self, self.activeYtDlpDownloadID == downloadID else { return }
                self.activeYtDlpDownloadID = nil
                self.isYtDlpDownloading = false
                switch result {
                case .success(let fileURL):
                    self.ytDlpDownloadProgress = 100
                    self.ytDlpDownloadedFileURL = fileURL
                    self.ytDlpErrorLog = nil
                case .failure(let error):
                    self.ytDlpErrorMessage = error.localizedDescription
                    self.ytDlpErrorLog = YtDlpService.shared.lastErrorLog
                }
            }
        )
    }

    func previewYtDlpFragment() {
        guard let sourceURL = URL(string: ytDlpURLInput),
              let range = ytDlpFragmentRange,
              let videoID = youTubeVideoID(from: sourceURL) else { return }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/embed/\(videoID)"
        components.queryItems = [
            URLQueryItem(name: "start", value: String(Int(range.lowerBound))),
            URLQueryItem(name: "end", value: String(Int(range.upperBound))),
            URLQueryItem(name: "autoplay", value: "1"),
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "rel", value: "0")
        ]
        ytDlpPreviewURL = components.url
    }

    private func youTubeVideoID(from url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        let pathComponents = url.pathComponents.filter { $0 != "/" }
        let candidate: String?

        if host == "youtu.be" {
            candidate = pathComponents.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") ||
                    host == "youtube-nocookie.com" || host.hasSuffix(".youtube-nocookie.com") {
            if let videoID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "v" })?
                .value {
                candidate = videoID
            } else if let marker = pathComponents.firstIndex(where: { $0 == "shorts" || $0 == "embed" }),
                      pathComponents.indices.contains(marker + 1) {
                candidate = pathComponents[marker + 1]
            } else {
                candidate = nil
            }
        } else {
            candidate = nil
        }

        guard let candidate,
              !candidate.isEmpty,
              candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return candidate
    }

    private func loadYtDlpDurationIfNeeded() {
        let input = ytDlpURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ytDlpDurationURL != input, !isLoadingYtDlpDuration else { return }
        isLoadingYtDlpDuration = true
        YtDlpService.shared.fetchDuration(videoURLString: input) { [weak self] duration in
            guard let self, self.ytDlpURLInput.trimmingCharacters(in: .whitespacesAndNewlines) == input else { return }
            self.isLoadingYtDlpDuration = false
            self.ytDlpDurationURL = input
            self.ytDlpVideoDuration = duration
            if let duration, duration > 0 {
                self.setYtDlpFragment(start: 0, end: min(duration, 60))
            }
        }
    }

    private func seconds(from input: String) -> Double? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        let values = parts.compactMap { Double($0) }
        guard (1...3).contains(parts.count),
              values.count == parts.count,
              values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }

        switch values.count {
        case 1: return values[0]
        case 2: return values[0] * 60 + values[1]
        default: return values[0] * 3600 + values[1] * 60 + values[2]
        }
    }

    private func formattedTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    func recordDynamicCrop(at time: Double, frameRate: Double?, cropRect: CGRect) {
        guard cropDynamicEnabled else { return }
        recordDynamicKeyframe(at: time, frameRate: frameRate, rect: cropRect, into: &cropDynamicKeyframes)
    }

    func recordDynamicColorRegion(at time: Double, frameRate: Double?, rect: CGRect) {
        guard colorAdjustments.regionEnabled, colorAdjustments.regionDynamicEnabled else { return }
        recordDynamicKeyframe(at: time, frameRate: frameRate, rect: rect, into: &colorRegionDynamicKeyframes)
    }

    private func recordDynamicKeyframe(
        at time: Double,
        frameRate: Double?,
        rect: CGRect,
        into keyframes: inout [Int: CropDynamicKeyframe]
    ) {
        let resolvedFrameRate = max(1.0, frameRate ?? videoInfo?.frameRate ?? 30.0)
        let boundaryTolerance = 0.5 / resolvedFrameRate
        var capturedTime = max(0, time)

        if !trimSegments.isEmpty {
            var isInsideAny = false
            for seg in trimSegments {
                let lowerBound = seg.start
                let upperBound = seg.end
                if capturedTime >= (lowerBound - boundaryTolerance) && capturedTime <= (upperBound + boundaryTolerance) {
                    isInsideAny = true
                    capturedTime = min(max(capturedTime, lowerBound), upperBound)
                    break
                }
            }
            if !isInsideAny { return }
        }

        let frameIndex = max(0, Int(round(capturedTime * resolvedFrameRate)))
        let targetFrameIndex = nearestDynamicKeyframe(to: frameIndex, toleranceFrames: 1, in: keyframes) ?? frameIndex
        let storedTime = keyframes[targetFrameIndex]?.time ?? capturedTime

        guard let cropValue = cropString(from: rect) else { return }
        keyframes[targetFrameIndex] = CropDynamicKeyframe(time: storedTime, crop: cropValue)
    }

    private func nearestDynamicKeyframe(
        to frameIndex: Int,
        toleranceFrames: Int,
        in keyframes: [Int: CropDynamicKeyframe]
    ) -> Int? {
        guard !keyframes.isEmpty else { return nil }
        var bestIndex: Int?
        var bestDistance = Int.max
        for existingIndex in keyframes.keys {
            let distance = abs(existingIndex - frameIndex)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = existingIndex
            }
        }
        guard let bestIndex, bestDistance <= toleranceFrames else { return nil }
        return bestIndex
    }

    private func ensureStartDynamicKeyframe() {
        guard cropDynamicEnabled else { return }
        ensureStartKeyframe(rect: cropRect, keyframes: &cropDynamicKeyframes, startFrameIndex: &dynamicStartFrameIndex)
    }

    private func ensureStartColorRegionDynamicKeyframe() {
        guard colorAdjustments.regionEnabled, colorAdjustments.regionDynamicEnabled else { return }
        ensureStartKeyframe(
            rect: colorAdjustments.regionRect,
            keyframes: &colorRegionDynamicKeyframes,
            startFrameIndex: &colorRegionStartFrameIndex
        )
    }

    private func ensureStartKeyframe(
        rect: CGRect,
        keyframes: inout [Int: CropDynamicKeyframe],
        startFrameIndex: inout Int?
    ) {
        let fps = max(1.0, videoInfo?.frameRate ?? 30.0)
        let startTime = resolvedDynamicBoundsTimes().start
        let startFrame = max(0, Int(round(startTime * fps)))

        if let previousStartFrame = startFrameIndex, previousStartFrame != startFrame {
            keyframes.removeValue(forKey: previousStartFrame)
        }

        if let existing = keyframes[startFrame] {
            keyframes[startFrame] = CropDynamicKeyframe(time: startTime, crop: existing.crop)
        } else if let cropValue = cropString(from: rect) {
            keyframes[startFrame] = CropDynamicKeyframe(time: startTime, crop: cropValue)
        }
        startFrameIndex = startFrame
    }

    private func ensureEndDynamicKeyframeForConversion() {
        guard cropDynamicEnabled else { return }
        ensureEndKeyframe(rect: cropRect, keyframes: &cropDynamicKeyframes, endFrameIndex: &dynamicAutoEndFrameIndex)
    }

    private func ensureEndColorRegionDynamicKeyframeForConversion() {
        guard colorAdjustments.regionEnabled, colorAdjustments.regionDynamicEnabled else { return }
        ensureEndKeyframe(
            rect: colorAdjustments.regionRect,
            keyframes: &colorRegionDynamicKeyframes,
            endFrameIndex: &colorRegionAutoEndFrameIndex
        )
    }

    private func ensureEndKeyframe(
        rect: CGRect,
        keyframes: inout [Int: CropDynamicKeyframe],
        endFrameIndex: inout Int?
    ) {
        let fps = max(1.0, videoInfo?.frameRate ?? 30.0)
        let endTime = resolvedDynamicBoundsTimes().end
        let endFrame = max(0, Int(round(endTime * fps)))

        if let previousEndFrame = endFrameIndex, previousEndFrame != endFrame {
            keyframes.removeValue(forKey: previousEndFrame)
        }

        guard let cropValue = cropString(from: rect) else { return }
        keyframes[endFrame] = CropDynamicKeyframe(time: endTime, crop: cropValue)
        endFrameIndex = endFrame
    }

    private func resolvedDynamicBoundsTimes() -> (start: Double, end: Double) {
        let sourceDuration = max(0.0, videoInfo?.duration ?? 0.0)
        let minStart = trimSegments.map { $0.start }.min()
        let maxEnd = trimSegments.map { $0.end }.max()
        let rawStart = max(0.0, minStart ?? 0.0)
        let defaultEnd = sourceDuration > 0 ? sourceDuration : rawStart
        let rawEnd = max(0.0, maxEnd ?? defaultEnd)

        return (start: min(rawStart, rawEnd), end: max(rawStart, rawEnd))
    }

    private func captureDynamicCropAspectRatioIfNeeded() {
        let width = max(0.0001, cropRect.width)
        let height = max(0.0001, cropRect.height)
        cropDynamicLockedAspectRatio = width / height
    }

    private func captureDynamicColorRegionAspectRatioIfNeeded() {
        let width = max(0.0001, colorAdjustments.regionRect.width)
        let height = max(0.0001, colorAdjustments.regionRect.height)
        colorRegionLockedAspectRatio = width / height
    }

    /// Interpolates `cropRect` from `cropDynamicKeyframes` at the given time.
    func updateCropRectFromDynamicKeyframes(at time: Double) {
        guard cropDynamicEnabled, !isDraggingCrop,
              let videoSize = videoInfo?.videoSize,
              let rect = CropDynamicKeyframe.interpolateNormalizedRect(
                  from: Array(cropDynamicKeyframes.values),
                  at: time,
                  videoSize: videoSize
              ),
              cropRect != rect else { return }
        cropRect = rect
    }

    /// Interpolates `colorAdjustments.regionRect` from `colorRegionDynamicKeyframes` at the given time.
    func updateColorRegionRectFromDynamicKeyframes(at time: Double) {
        guard colorAdjustments.regionEnabled,
              colorAdjustments.regionDynamicEnabled,
              !isDraggingColorRegion,
              let videoSize = videoInfo?.videoSize,
              let rect = CropDynamicKeyframe.interpolateNormalizedRect(
                  from: Array(colorRegionDynamicKeyframes.values),
                  at: time,
                  videoSize: videoSize
              ),
              colorAdjustments.regionRect != rect else { return }
        colorAdjustments.regionRect = rect
    }

    private func cropString(from normalizedRect: CGRect) -> String? {
        guard let videoSize = videoInfo?.videoSize else { return nil }
        let rect = clampNormalizedRect(normalizedRect)
        let totalW = max(2, (Int(abs(videoSize.width)) / 2) * 2)
        let totalH = max(2, (Int(abs(videoSize.height)) / 2) * 2)

        var w = max(2, (Int(rect.size.width * CGFloat(totalW)) / 2) * 2)
        var h = max(2, (Int(rect.size.height * CGFloat(totalH)) / 2) * 2)
        w = min(w, totalW)
        h = min(h, totalH)
        var x = (Int(rect.origin.x * CGFloat(totalW)) / 2) * 2
        var y = (Int(rect.origin.y * CGFloat(totalH)) / 2) * 2
        x = max(0, min(totalW - w, x))
        y = max(0, min(totalH - h, y))
        return "\(x):\(y):\(w):\(h)"
    }

    private func clampNormalizedRect(_ rect: CGRect) -> CGRect {
        var normalized = rect
        normalized.origin.x = max(0, min(1, normalized.origin.x))
        normalized.origin.y = max(0, min(1, normalized.origin.y))
        normalized.size.width = max(0.0001, min(1 - normalized.origin.x, normalized.size.width))
        normalized.size.height = max(0.0001, min(1 - normalized.origin.y, normalized.size.height))
        return normalized
    }

    var dynamicSpeedPointsSorted: [SpeedMapPoint] {
        dynamicSpeedPoints.sorted { $0.time < $1.time }
    }

    func resolvedDynamicSpeedBoundsTimes() -> (start: Double, end: Double) {
        let sourceDuration = max(0.0, videoInfo?.duration ?? 0.0)
        let minStart = trimSegments.map { $0.start }.min()
        let maxEnd = trimSegments.map { $0.end }.max()
        let rawStart = max(0.0, minStart ?? 0.0)
        let defaultEnd: Double
        if let maxEnd {
            defaultEnd = max(0.0, maxEnd)
        } else if sourceDuration > 0 {
            defaultEnd = sourceDuration
        } else {
            defaultEnd = max(rawStart, liveCurrentTime)
        }
        let rawEnd = max(0.0, maxEnd ?? defaultEnd)
        return (start: min(rawStart, rawEnd), end: max(rawStart, rawEnd))
    }

    func upsertDynamicSpeedPoint(at time: Double, speedPercent: Double) {
        guard dynamicSpeedEnabled else { return }

        let bounds = resolvedDynamicSpeedBoundsTimes()
        guard bounds.end >= bounds.start else { return }

        let clampedTime = min(max(time, bounds.start), bounds.end)
        let clampedSpeedPercent = min(max(speedPercent, 1.0), 100.0)
        let speedFactor = clampedSpeedPercent / 100.0
        let point = SpeedMapPoint(time: clampedTime, speed: speedFactor)

        let tolerance = max(0.05, (bounds.end - bounds.start) / 200.0)
        if let existingIndex = nearestDynamicSpeedPointIndex(to: clampedTime, tolerance: tolerance) {
            dynamicSpeedPoints[existingIndex] = point
        } else {
            dynamicSpeedPoints.append(point)
        }

        dynamicSpeedPoints = normalizedDynamicSpeedPoints(
            dynamicSpeedPoints,
            bounds: bounds,
            includeBoundaries: true
        )
    }

    func updateDynamicSpeedPoint(time: Double, speedPercent: Double) {
        guard dynamicSpeedEnabled else { return }

        let bounds = resolvedDynamicSpeedBoundsTimes()
        guard bounds.end >= bounds.start else { return }

        let clampedSpeedPercent = min(max(speedPercent, 1.0), 100.0)
        let speedFactor = clampedSpeedPercent / 100.0
        let tolerance = max(0.05, (bounds.end - bounds.start) / 200.0)

        guard let index = nearestDynamicSpeedPointIndex(to: time, tolerance: tolerance) else {
            upsertDynamicSpeedPoint(at: time, speedPercent: speedPercent)
            return
        }

        let current = dynamicSpeedPoints[index]
        dynamicSpeedPoints[index] = SpeedMapPoint(time: current.time, speed: speedFactor)
        dynamicSpeedPoints = normalizedDynamicSpeedPoints(
            dynamicSpeedPoints,
            bounds: bounds,
            includeBoundaries: true
        )
    }

    func replaceDynamicSpeedPoints(_ points: [SpeedMapPoint]) {
        dynamicSpeedPoints = normalizedDynamicSpeedPoints(
            points,
            bounds: resolvedDynamicSpeedBoundsTimes(),
            includeBoundaries: true
        )
    }

    func resetDynamicSpeedPoints() {
        dynamicSpeedPoints.removeAll()
        if dynamicSpeedEnabled {
            ensureDynamicSpeedBoundaryPoints()
        }
    }

    func deleteDynamicSpeedPoint(near time: Double) {
        guard !dynamicSpeedPoints.isEmpty else { return }

        let bounds = resolvedDynamicSpeedBoundsTimes()
        let tolerance = max(0.05, (bounds.end - bounds.start) / 200.0)
        guard let index = nearestDynamicSpeedPointIndex(to: time, tolerance: tolerance) else { return }
        dynamicSpeedPoints.remove(at: index)
        dynamicSpeedPoints = normalizedDynamicSpeedPoints(
            dynamicSpeedPoints,
            bounds: bounds,
            includeBoundaries: true
        )
    }

    private func nearestDynamicSpeedPointIndex(to time: Double, tolerance: Double) -> Int? {
        guard !dynamicSpeedPoints.isEmpty else { return nil }

        var bestIndex: Int?
        var bestDistance = Double.greatestFiniteMagnitude

        for (index, point) in dynamicSpeedPoints.enumerated() {
            let distance = abs(point.time - time)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }

        guard let bestIndex, bestDistance <= tolerance else { return nil }
        return bestIndex
    }

    private func ensureDynamicSpeedBoundaryPoints() {
        let bounds = resolvedDynamicSpeedBoundsTimes()
        dynamicSpeedPoints = normalizedDynamicSpeedPoints(
            dynamicSpeedPoints,
            bounds: bounds,
            includeBoundaries: true
        )
    }

    private func normalizedDynamicSpeedPoints(
        _ points: [SpeedMapPoint],
        bounds: (start: Double, end: Double),
        includeBoundaries: Bool
    ) -> [SpeedMapPoint] {
        guard bounds.end >= bounds.start else { return [] }

        let epsilon = 0.000001
        let normalized = points
            .filter { point in
                point.time.isFinite && point.speed.isFinite &&
                point.time >= (bounds.start - epsilon) &&
                point.time <= (bounds.end + epsilon)
            }
            .map { point in
                SpeedMapPoint(
                    time: min(max(point.time, bounds.start), bounds.end),
                    speed: min(max(point.speed, 0.01), 1.0)
                )
            }
            .sorted { lhs, rhs in
                if abs(lhs.time - rhs.time) < epsilon {
                    return lhs.speed < rhs.speed
                }
                return lhs.time < rhs.time
            }

        if normalized.isEmpty, includeBoundaries {
            if bounds.end > bounds.start {
                return [
                    SpeedMapPoint(time: bounds.start, speed: 1.0),
                    SpeedMapPoint(time: bounds.end, speed: 1.0)
                ]
            }
            return [SpeedMapPoint(time: bounds.start, speed: 1.0)]
        }

        var deduped: [SpeedMapPoint] = []
        deduped.reserveCapacity(normalized.count)
        for point in normalized {
            if let last = deduped.last, abs(last.time - point.time) < epsilon {
                deduped[deduped.count - 1] = point
            } else {
                deduped.append(point)
            }
        }

        guard includeBoundaries else { return deduped }
        guard !deduped.isEmpty else { return [] }

        if bounds.end > bounds.start {
            if let first = deduped.first, first.time > (bounds.start + epsilon) {
                deduped.insert(
                    SpeedMapPoint(time: bounds.start, speed: first.speed),
                    at: 0
                )
            } else if let first = deduped.first, abs(first.time - bounds.start) >= epsilon {
                deduped[0] = SpeedMapPoint(time: bounds.start, speed: first.speed)
            }

            if let last = deduped.last, last.time < (bounds.end - epsilon) {
                deduped.append(SpeedMapPoint(time: bounds.end, speed: last.speed))
            } else if let last = deduped.last, abs(last.time - bounds.end) >= epsilon {
                deduped[deduped.count - 1] = SpeedMapPoint(time: bounds.end, speed: last.speed)
            }
        } else if let first = deduped.first {
            deduped = [SpeedMapPoint(time: bounds.start, speed: first.speed)]
        }

        return deduped
    }

    func persistOutputDirectory() {
        storedOutputDirectory = outputDirectory.rawValue
    }
    
    private enum RegionTrackingTarget {
        case crop
        case colorRegion
    }

    func startConversion() {
        guard let inputURL = selectedFileURL else {
            errorMessage = lang?.t("error.no_file_selected") ?? "No file selected"
            return
        }

        prepareConversionState()

        let needsCropTrack = cropEnabled && cropTrackerEnabled && !hasTrackedCrop
        let needsColorTrack = colorAdjustments.regionEnabled && colorRegionTrackerEnabled && !hasTrackedColorRegion
        if needsCropTrack || needsColorTrack {
            runPendingTrackersAndConvert(
                inputURL: inputURL,
                trackCrop: needsCropTrack,
                trackColorRegion: needsColorTrack
            )
            return
        }

        continueConversion(using: inputURL)
    }

    /// Runs crop tracker calculation ahead of conversion so the user can preview the result.
    func calculateCropTracking() {
        calculateTracking(for: .crop)
    }

    /// Runs color region tracker calculation ahead of conversion so the user can preview the result.
    func calculateColorRegionTracking() {
        calculateTracking(for: .colorRegion)
    }

    private func calculateTracking(for target: RegionTrackingTarget) {
        guard let inputURL = selectedFileURL else {
            errorMessage = lang?.t("error.no_file_selected") ?? "No file selected"
            return
        }

        switch target {
        case .crop:
            guard !isTrackingCrop else { return }
            isTrackingCrop = true
        case .colorRegion:
            guard !isTrackingColorRegion else { return }
            isTrackingColorRegion = true
        }

        statusMessage = lang?.t("status.tracking_crop") ?? "Tracking selected area..."
        let jobID = UUID()
        switch target {
        case .crop: activeTrackerJobID = jobID
        case .colorRegion: activeColorRegionTrackerJobID = jobID
        }

        let initialRect = target == .crop ? cropRect : colorAdjustments.regionRect
        let trackerPivot = target == .crop ? cropTrackerPivot : colorRegionTrackerPivot
        let trackerScale = target == .crop ? cropTrackerScale : colorRegionTrackerScale
        let trimStartValue = trimSegments.map { $0.start }.min()
        let trimEndValue = trimSegments.map { $0.end }.max()
        let info = videoInfo

        Task(priority: .userInitiated) { [weak self] in
            do {
                let trackedKeyframes = try await CropTrackerService.track(
                    inputURL: inputURL,
                    initialCropRect: initialRect,
                    trackerPivot: trackerPivot,
                    trackerScale: trackerScale,
                    trimStart: trimStartValue,
                    trimEnd: trimEndValue,
                    videoInfo: info
                )

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let currentJobID = target == .crop ? self.activeTrackerJobID : self.activeColorRegionTrackerJobID
                    guard currentJobID == jobID else { return }

                    self.applyTrackedResult(trackedKeyframes, for: target)
                    let format = self.lang?.t("crop.tracked_success") ?? "✓ %d frames tracked"
                    self.statusMessage = String(format: format, trackedKeyframes.count)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let currentJobID = target == .crop ? self.activeTrackerJobID : self.activeColorRegionTrackerJobID
                    guard currentJobID == jobID else { return }
                    self.handleTrackerFailure(error, for: target, cancelConversion: false)
                }
            }
        }
    }

    func cancelCropTracking() {
        guard isTrackingCrop else { return }
        activeTrackerJobID = nil
        isTrackingCrop = false
        statusMessage = lang?.t("status.tracking_cancelled") ?? "Tracking cancelled"
    }

    func cancelColorRegionTracking() {
        guard isTrackingColorRegion else { return }
        activeColorRegionTrackerJobID = nil
        isTrackingColorRegion = false
        statusMessage = lang?.t("status.tracking_cancelled") ?? "Tracking cancelled"
    }

    var maxOutputSizeMB: Int? {
        let trimmed = maxOutputSizeMBInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Int(trimmed), value > 0 else { return nil }
        return value
    }

    private func prepareConversionState() {
        isProcessing = true
        progress = 0
        statusMessage = lang?.t("status.preparing_conversion") ?? "Preparing conversion..."
        errorMessage = nil
        errorLog = nil
    }

    private func runPendingTrackersAndConvert(inputURL: URL, trackCrop: Bool, trackColorRegion: Bool) {
        statusMessage = lang?.t("status.tracking_crop") ?? "Tracking selected area..."
        let trimStartValue = trimSegments.map { $0.start }.min()
        let trimEndValue = trimSegments.map { $0.end }.max()
        let info = videoInfo

        let cropJobID = trackCrop ? UUID() : nil
        let colorJobID = trackColorRegion ? UUID() : nil
        if let cropJobID {
            isTrackingCrop = true
            activeTrackerJobID = cropJobID
        }
        if let colorJobID {
            isTrackingColorRegion = true
            activeColorRegionTrackerJobID = colorJobID
        }

        let cropParams = (rect: cropRect, pivot: cropTrackerPivot, scale: cropTrackerScale)
        let colorParams = (rect: colorAdjustments.regionRect, pivot: colorRegionTrackerPivot, scale: colorRegionTrackerScale)

        Task(priority: .userInitiated) { [weak self] in
            do {
                if trackCrop, let cropJobID {
                    let tracked = try await CropTrackerService.track(
                        inputURL: inputURL,
                        initialCropRect: cropParams.rect,
                        trackerPivot: cropParams.pivot,
                        trackerScale: cropParams.scale,
                        trimStart: trimStartValue,
                        trimEnd: trimEndValue,
                        videoInfo: info
                    )
                    try await MainActor.run {
                        guard let self, self.activeTrackerJobID == cropJobID, self.isProcessing else {
                            throw CancellationError()
                        }
                        self.applyTrackedResult(tracked, for: .crop)
                    }
                }

                if trackColorRegion, let colorJobID {
                    let tracked = try await CropTrackerService.track(
                        inputURL: inputURL,
                        initialCropRect: colorParams.rect,
                        trackerPivot: colorParams.pivot,
                        trackerScale: colorParams.scale,
                        trimStart: trimStartValue,
                        trimEnd: trimEndValue,
                        videoInfo: info
                    )
                    try await MainActor.run {
                        guard let self, self.activeColorRegionTrackerJobID == colorJobID, self.isProcessing else {
                            throw CancellationError()
                        }
                        self.applyTrackedResult(tracked, for: .colorRegion)
                    }
                }

                await MainActor.run { [weak self] in
                    guard let self, self.isProcessing else { return }
                    self.continueConversion(using: inputURL)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if trackCrop { self.handleTrackerFailure(error, for: .crop, cancelConversion: true) }
                    if trackColorRegion { self.handleTrackerFailure(error, for: .colorRegion, cancelConversion: true) }
                }
            }
        }
    }

    private func applyTrackedResult(_ trackedKeyframes: [CropDynamicKeyframe], for target: RegionTrackingTarget) {
        let fps = max(1.0, videoInfo?.frameRate ?? 30.0)
        var mapped: [Int: CropDynamicKeyframe] = [:]
        for keyframe in trackedKeyframes {
            let index = max(0, Int(round(keyframe.time * fps)))
            mapped[index] = keyframe
        }

        switch target {
        case .crop:
            activeTrackerJobID = nil
            isTrackingCrop = false
            hasTrackedCrop = true
            cropDynamicEnabled = true
            cropDynamicKeyframes = mapped
            dynamicStartFrameIndex = mapped.keys.min()
            dynamicAutoEndFrameIndex = mapped.keys.max()
            updateCropRectFromDynamicKeyframes(at: liveCurrentTime)
        case .colorRegion:
            activeColorRegionTrackerJobID = nil
            isTrackingColorRegion = false
            hasTrackedColorRegion = true
            colorAdjustments.regionDynamicEnabled = true
            colorRegionDynamicKeyframes = mapped
            colorRegionStartFrameIndex = mapped.keys.min()
            colorRegionAutoEndFrameIndex = mapped.keys.max()
            updateColorRegionRectFromDynamicKeyframes(at: liveCurrentTime)
        }
    }

    private func handleTrackerFailure(_ error: Error, for target: RegionTrackingTarget, cancelConversion: Bool) {
        switch target {
        case .crop:
            activeTrackerJobID = nil
            isTrackingCrop = false
            hasTrackedCrop = false
        case .colorRegion:
            activeColorRegionTrackerJobID = nil
            isTrackingColorRegion = false
            hasTrackedColorRegion = false
        }
        if cancelConversion {
            isProcessing = false
        }
        statusMessage = lang?.t("status.conversion_error") ?? "Conversion error"
        errorMessage = lang?.t("error.tracker_failed") ?? "Unable to track selected area"
        errorLog = error.localizedDescription
    }

    private func continueConversion(using inputURL: URL) {
        activeTrackerJobID = nil
        activeColorRegionTrackerJobID = nil

        if cropDynamicEnabled && (!cropTrackerEnabled || cropDynamicKeyframes.isEmpty) {
            ensureStartDynamicKeyframe()
            ensureEndDynamicKeyframeForConversion()
        }
        if colorAdjustments.regionEnabled && colorAdjustments.regionDynamicEnabled
            && (!colorRegionTrackerEnabled || colorRegionDynamicKeyframes.isEmpty)
        {
            ensureStartColorRegionDynamicKeyframe()
            ensureEndColorRegionDynamicKeyframeForConversion()
        }
        if dynamicSpeedEnabled {
            ensureDynamicSpeedBoundaryPoints()
        }

        // Crear ruta de salida
        let outputDir = outputDirectory.resolveURL()
        let outputURL = OutputFileNameGenerator.nextAvailableOutputURL(
            inputURL: inputURL,
            outputDirectory: outputDir,
            format: selectedFormat
        )
        self.outputFileURL = outputURL
        
        print("🔹 FFmpeg TRIM SEGMENTS: \(trimSegments.count)")

        let request = FFmpegConversionRequest(
            inputURL: inputURL,
            outputURL: outputURL,
            format: selectedFormat,
            resolution: selectedResolution,
            quality: Int(quality),
            speedPercent: speedPercent,
            maxOutputSizeMB: maxOutputSizeMB,
            dynamicSpeedEnabled: dynamicSpeedEnabled,
            dynamicSpeedPoints: dynamicSpeedPointsSorted,
            useGPU: useGPU,
            stabilizationLevel: stabilizationEnabled ? stabilizationLevel : nil,
            loopEnabled: loopEnabled,
            reverseEnabled: reverseEnabled,
            superCompression: superCompression,
            superCompressionGPU: superCompressionGPU,
            trimSegments: trimSegments,
            videoInfo: videoInfo,
            cropEnable: cropEnabled,
            cropDynamicEnabled: cropDynamicEnabled,
            cropDynamicKeyframes: Array(cropDynamicKeyframes.values),
            cropRec: cropRect,
            colorAdjustments: colorAdjustments,
            frameRateSettings: frameRateSettings,
            watermarkConfig: watermarkConfig.isEnabled ? watermarkConfig : nil,
            progressCallback: { [weak self] progress in
                DispatchQueue.main.async {
                    self?.progress = progress
                    self?.updateStatusMessage(progress: progress)
                }
            },
            completionCallback: { [weak self] result in
                DispatchQueue.main.async {
                    self?.handleConversionResult(result)
                }
            },
            rifeExecutablePath: rifeExecutablePath.isEmpty ? nil : rifeExecutablePath, denoiseLevel: denoiseLevel
        )
        
        FFmpegConverter.shared.convert(request)
    }

    
    func stopConversion() {
        FFmpegConverter.shared.cancel()
        isProcessing = false
        isTrackingCrop = false
        isTrackingColorRegion = false
        activeTrackerJobID = nil
        activeColorRegionTrackerJobID = nil
        statusMessage = lang?.t("status.conversion_cancelled") ?? "Conversion cancelled"
    }

    private func updateStatusMessage(progress: Double) {
        let time = formatTime(secondsElapsed: progress * 100.0 / estimatedDuration)
        statusMessage = "\(lang?.t("status.processing_progress_time") ?? "Processing") \(Int(progress))% - \(time)"
    }
    
    private func handleConversionResult(_ result: Result<URL, FFmpegError>) {
        switch result {
        case .success(let outputURL):
            isProcessing = false
            isTrackingCrop = false
            isTrackingColorRegion = false
            progress = 100
            statusMessage = lang?.t("status.conversion_completed") ?? "Conversion completed"
            
            clearStatusTask?.cancel()
            let task = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                
                // Solo borrar si NO volvió a iniciar otra conversión
                if self.isProcessing == false {
                    self.statusMessage = ""
                    self.progress = 0
                }
            }
                
            clearStatusTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: task)
            openInFinder(outputURL)
            
        case .failure(let error):
            isProcessing = false
            isTrackingCrop = false
            isTrackingColorRegion = false
            errorMessage = error.errorDescription
            errorLog = FFmpegConverter.shared.lastErrorLog
            statusMessage = lang?.t("status.conversion_error") ?? "Conversion error"
        }
    }
    
    private func openInFinder(_ fileURL: URL) {
        NSWorkspace.shared.selectFile(fileURL.path, inFileViewerRootedAtPath: "")
    }
    
    private func formatTime(secondsElapsed: Double) -> String {
        let hours = Int(secondsElapsed / 3600)
        let minutes = Int((secondsElapsed / 60).truncatingRemainder(dividingBy: 60))
        let seconds = Int(secondsElapsed.truncatingRemainder(dividingBy: 60))
        
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }
    
    private var estimatedDuration: Double {
        // Esto se podrá mejorar obteniendo la duración real del video
        return 300 // 5 minutos por defecto
    }
    
    private var outputFileURL: URL?
    
    func checkForUpdates() async {
        do {
            let latest = try await fetchLatestInfo()
            let currentVersion = getCurrentVersion()
            
            if isNewerVersion(latest.version, than: currentVersion) {
                await MainActor.run {
                    self.hasUpdateAvailable = true
                    self.latestDownloadURL = latest.downloads?.macosUniversal.url
                }
            } else {
                await MainActor.run {
                    self.hasUpdateAvailable = false
                }
            }
        } catch {
            print("Error checking updates: \(error)")
        }
    }
    
    private func getCurrentVersion() -> String {
        Bundle.main.appVersion
    }
    
    private func fetchLatestInfo() async throws -> LatestInfo {
        guard let url = URL(string: "https://raw.githubusercontent.com/argorar/LazyConverter/main/latest.json") else {
            throw URLError(.badURL)
        }
        
        let (data, response) = try await URLSession.shared.data(from: url)
        
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        
        return try JSONDecoder().decode(LatestInfo.self, from: data)
    }

    
    private func isNewerVersion(_ remote: String, than current: String) -> Bool {
        let remoteComponents = remote.split(separator: ".").compactMap { Int($0) }
        let currentComponents = current.split(separator: ".").compactMap { Int($0) }
        
        for (i, remoteVer) in remoteComponents.enumerated() where i < currentComponents.count {
            if remoteVer > currentComponents[i] { return true }
            if remoteVer < currentComponents[i] { return false }
        }
        return remoteComponents.count > currentComponents.count
    }
    
    @MainActor
    func openUpdateDialog() {
        guard hasUpdateAvailable else { return }
        self.showUpdateDialog = true
    }
}
