//
//  VideoPreviewPanel.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 25/12/25.
//

import AVFoundation
import AppKit
import SwiftUI

struct VideoPreviewPanel: View {
    @ObservedObject var viewModel: VideoConversionViewModel
    @EnvironmentObject var lang: LanguageManager
    @Binding var player: AVPlayer?
    let videoInfo: VideoInfo?
    @State private var timeObserver: Any?
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var timer: Timer? = nil
    @State private var isSeekingToTrimBound = false
    @State private var isUserScrubbing = false
    @State private var wasPlayingBeforeScrub = false
    @State private var isPlayerPlaying = false
    @State private var isPlayerMuted = false
    @State private var scrubPosition: Double = 0
    @State private var isLoadingAssetDuration = false
    @State private var keyEventMonitor: Any?
    @State private var scrollEventMonitor: Any?
    @State private var isHoveringSeekSlider = false
    @State private var isPointerDragScrubbing = false
    @State private var fullscreenWindowController: FullscreenPlayerWindowController?
    @State private var colorFilterGeneration: Int = 0
    @State private var colorFilterWorkItem: DispatchWorkItem?
    private let playerControlButtonSize: CGFloat = 28
    private let trimJumpButtonWidth: CGFloat = 84
    private let trimJumpButtonHeight: CGFloat = 28

    var body: some View {
        VStack(spacing: 12) {

            // Player
            if let unwrappedPlayer = player, unwrappedPlayer.currentItem != nil {
                PlayerSurfaceView(player: unwrappedPlayer, onDoubleClick: { openFullscreen() })
                    .frame(height: 500)
                    .clipped()
                    .cornerRadius(8)
                    .overlay {
                        GeometryReader { geo in
                            ZStack(alignment: .bottomLeading) {
                                if viewModel.cropEnabled {
                                    CropOverlayView(
                                        cropRect: $viewModel.cropRect,
                                        isDraggingCrop: $viewModel.isDraggingCrop,
                                        trackerPivot: $viewModel.cropTrackerPivot,
                                        trackerScale: $viewModel.cropTrackerScale,
                                        videoSize: CGSize(
                                            width: Double(abs(videoInfo?.videoSize.width ?? 200)),
                                            height: Double(abs(videoInfo?.videoSize.height ?? 500))),
                                        playerFrame: CGRect(
                                            x: 0, y: 0, width: geo.size.width,
                                            height: geo.size.height),
                                        showTrackerTarget: viewModel.cropTrackerEnabled,
                                        lockedAspectRatio: viewModel.cropDynamicLockedAspectRatio ?? viewModel.effectiveLockedNormalizedAspectRatio,
                                        onCropDragged: { cropRect in
                                            let currentFrameTime = currentOverlayTime()
                                            viewModel.recordDynamicCrop(
                                                at: currentFrameTime,
                                                frameRate: videoInfo?.frameRate,
                                                cropRect: cropRect
                                            )
                                        }
                                    )
                                }

                                if viewModel.colorAdjustments.regionEnabled && viewModel.isColorRegionOverlayVisible {
                                    CropOverlayView(
                                        cropRect: $viewModel.colorAdjustments.regionRect,
                                        isDraggingCrop: $viewModel.isDraggingColorRegion,
                                        trackerPivot: $viewModel.colorRegionTrackerPivot,
                                        trackerScale: $viewModel.colorRegionTrackerScale,
                                        videoSize: CGSize(
                                            width: Double(abs(videoInfo?.videoSize.width ?? 200)),
                                            height: Double(abs(videoInfo?.videoSize.height ?? 500))),
                                        playerFrame: CGRect(
                                            x: 0, y: 0, width: geo.size.width,
                                            height: geo.size.height),
                                        showTrackerTarget: viewModel.colorRegionTrackerEnabled,
                                        lockedAspectRatio: viewModel.colorRegionLockedAspectRatio,
                                        dimOutside: false,
                                        borderColor: .cyan,
                                        onCropDragged: { regionRect in
                                            let currentFrameTime = currentOverlayTime()
                                            viewModel.recordDynamicColorRegion(
                                                at: currentFrameTime,
                                                frameRate: videoInfo?.frameRate,
                                                rect: regionRect
                                            )
                                        }
                                    )
                                }

                                if viewModel.watermarkConfig.isEnabled {
                                    WatermarkOverlayView(
                                        watermarkConfig: $viewModel.watermarkConfig,
                                        videoSize: CGSize(
                                            width: Double(abs(videoInfo?.videoSize.width ?? 200)),
                                            height: Double(abs(videoInfo?.videoSize.height ?? 500))),
                                        playerFrame: CGRect(
                                            x: 0, y: 0, width: geo.size.width,
                                            height: geo.size.height),
                                        cropRect: viewModel.cropEnabled ? viewModel.cropRect : nil
                                    )
                                }

                                if viewModel.dynamicSpeedEnabled {
                                    DynamicSpeedOverlayView(
                                        points: viewModel.dynamicSpeedPointsSorted,
                                        bounds: viewModel.resolvedDynamicSpeedBoundsTimes(),
                                        currentTime: currentTime,
                                        fallbackEnd: max(duration, videoInfo?.duration ?? 0.0),
                                        onAddPoint: { time, speedPercent in
                                            viewModel.upsertDynamicSpeedPoint(
                                                at: time, speedPercent: speedPercent)
                                        },
                                        onUpdatePoint: { time, speedPercent in
                                            viewModel.updateDynamicSpeedPoint(
                                                time: time, speedPercent: speedPercent)
                                        },
                                        onDeletePoint: { time in
                                            viewModel.deleteDynamicSpeedPoint(near: time)
                                        },
                                        onReplaceAllPoints: { newPoints in
                                            viewModel.replaceDynamicSpeedPoints(newPoints)
                                        }
                                    )
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 10)
                                }
                            }
                        }
                        .allowsHitTesting(
                            viewModel.cropEnabled
                            || (viewModel.colorAdjustments.regionEnabled && viewModel.isColorRegionOverlayVisible)
                            || viewModel.watermarkConfig.isEnabled
                            || viewModel.dynamicSpeedEnabled
                        )
                    }
            } else {
                ZStack {
                    Color.gray.opacity(0.3)
                    Text(lang.t("player.waiting"))
                }
                .frame(height: 300)
                .cornerRadius(8)
            }

            if player?.currentItem != nil {
                HStack(spacing: 8) {
                    Button(action: togglePlayback) {
                        Image(systemName: isPlayerPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .frame(width: playerControlButtonSize, height: playerControlButtonSize)

                    Slider(
                        value: $scrubPosition,
                        in: sliderRange,
                        onEditingChanged: handleScrubbingChanged
                    )
                    .tint(.accentColor)
                    .background {
                        GeometryReader { geo in
                            sliderBackground(geo: geo)
                        }
                    }
                    .overlay {
                        GeometryReader { geo in
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(sliderDragGesture(geoWidth: geo.size.width))
                        }
                    }
                    .onHover { hovering in
                        isHoveringSeekSlider = hovering
                    }

                    Button(action: toggleMute) {
                        Image(systemName: muteButtonIconName)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: playerControlButtonSize, height: playerControlButtonSize)
                    .disabled(!hasAudioInCurrentVideo)
                    .help(lang.t("player.mute"))

                    Button(action: captureSnapshot) {
                        Image(systemName: "camera")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: playerControlButtonSize, height: playerControlButtonSize)
                    .help(lang.t("player.snapshot"))

                    Button(action: openFullscreen) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: playerControlButtonSize, height: playerControlButtonSize)
                    .help(lang.t("player.fullscreen"))

                    Text(formatTime(scrubPosition))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(width: 70, alignment: .trailing)
                }
            }

            if let activeSegID = viewModel.activeTrimSegmentID, let seg = viewModel.trimSegments.first(where: { $0.id == activeSegID }) {
                HStack(spacing: 8) {
                    Button(action: {
                        guard let player = player else { return }
                        seekToTrimBound(player: player, seconds: seg.start, keepPlaying: false)
                    }) {
                        Label(lang.t("button.start"), systemImage: "backward.frame")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(6)

                    Button(action: {
                        guard let player = player else { return }
                        seekToTrimBound(player: player, seconds: seg.end, keepPlaying: false)
                    }) {
                        HStack(spacing: 4) {
                            Text(lang.t("button.end"))
                                .font(.system(size: 11, weight: .medium))
                            Image(systemName: "forward.frame")
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(6)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 4)
            }

            if let info = videoInfo {
                VideoPreviewView(videoInfo: info)
            }

        }
        .cornerRadius(12)
        .onAppear {
            startLiveTimer()
            updateDuration(player)
            setupPlayerObserver()
            applyVideoFilters()
            isPlayerMuted = player?.isMuted ?? false
            syncMuteButtonState()
            installKeyboardMonitor()
            installScrollMonitor()
        }
        .onDisappear {
            colorFilterWorkItem?.cancel()
            colorFilterWorkItem = nil
            stopLiveTimer()
            removePlayerObserver()
            removeKeyboardMonitor()
            removeScrollMonitor()
            fullscreenWindowController?.close()
            fullscreenWindowController = nil
            player?.pause()
            player = nil
        }
        .onChange(of: player) { oldValue, newValue in
            updateDuration(newValue)
            isPlayerPlaying = false
            isPlayerMuted = newValue?.isMuted ?? false
            syncMuteButtonState()
            removePlayerObserver()
            setupPlayerObserver()
            applyVideoFilters()
        }
        .onChange(of: videoInfo?.duration) { _, _ in
            updateDuration(player)
            applyVideoFilters()
        }
        .onChange(of: videoInfo?.hasAudio) { _, _ in
            syncMuteButtonState()
        }
        .onChange(of: viewModel.speedPercent) { oldValue, newValue in
            updatePlayerRate(newValue, allowStartPlayback: false)
        }
        .onChange(of: scrubPosition) { _, newValue in
            handleScrubPositionChanged(newValue)
        }
        .onChange(of: viewModel.colorAdjustments) { oldValue, newValue in
            if oldValue.needsPreviewRebuild(comparedTo: newValue) {
                applyVideoFilters()
            }
        }
        .onChange(of: viewModel.trimSegments) { oldValue, newValue in
            if let player = player {
                self.enforceTrimBoundsIfNeeded(time: self.currentTime, duration: self.duration, player: player)
            }
        }
        .onChange(of: viewModel.cropDynamicEnabled) { oldValue, newValue in
            guard newValue, let player = player else { return }
            let minStart = viewModel.trimSegments.map { $0.start }.min()
            let start = max(0, minStart ?? 0)
            seekToTrimBound(player: player, seconds: start, keepPlaying: false)
        }
    }

    private func closePlayer(_ fileURL: String?) {
        if fileURL == nil {
            player?.pause()
            player = nil
        }
    }

    private var hasAudioInCurrentVideo: Bool {
        videoInfo?.hasAudio ?? true
    }

    private var muteButtonIconName: String {
        if !hasAudioInCurrentVideo {
            return "speaker.slash.fill"
        }
        return isPlayerMuted ? "speaker.slash.fill" : "speaker.2.fill"
    }

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKeyDown(event)
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
    }

    private func installScrollMonitor() {
        removeScrollMonitor()
        scrollEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            handleScrollWheel(event)
        }
    }

    private func removeScrollMonitor() {
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
            scrollEventMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard player?.currentItem != nil else { return event }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) || modifiers.contains(.option)
            || modifiers.contains(.control)
        {
            return event
        }

        if event.charactersIgnoringModifiers?.lowercased() == "m" {
            toggleMute()
            return nil
        }

        if event.charactersIgnoringModifiers?.lowercased() == "e" {
            captureSnapshot()
            return nil
        }

        if event.charactersIgnoringModifiers?.lowercased() == "f" {
            openFullscreen()
            return nil
        }

        switch event.keyCode {
        case 49:  // Space
            if modifiers.contains(.shift) {
                return event
            }
            togglePlayback()
            return nil
        case 123:  // Left arrow
            if modifiers.contains(.shift) {
                return event
            }
            stepByFrame(direction: -1)
            return nil
        case 124:  // Right arrow
            if modifiers.contains(.shift) {
                return event
            }
            stepByFrame(direction: 1)
            return nil
        default:
            return event
        }
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard isHoveringSeekSlider, let player else { return event }
        guard player.currentItem != nil else { return event }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) || modifiers.contains(.option)
            || modifiers.contains(.control)
        {
            return event
        }

        let dominantDelta =
            abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX
            : event.scrollingDeltaY

        if abs(dominantDelta) < 0.0001 {
            return nil
        }

        let fps = max(1.0, videoInfo?.frameRate ?? 30.0)
        let frameStep = 1.0 / fps
        let sensitivity = event.hasPreciseScrollingDeltas ? 2.0 : 4.0
        let deltaSeconds = -Double(dominantDelta) * frameStep * sensitivity
        let targetSeconds = boundedPlaybackTime(scrubPosition + deltaSeconds)

        player.pause()
        isPlayerPlaying = false

        let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)

        if abs(scrubPosition - targetSeconds) > 0.01 { scrubPosition = targetSeconds }
        if abs(currentTime - targetSeconds) > 0.01 { currentTime = targetSeconds }
        if abs(viewModel.liveCurrentTime - targetSeconds) > 0.01 {
            viewModel.liveCurrentTime = targetSeconds
        }
        viewModel.updateCropRectFromDynamicKeyframes(at: targetSeconds)
        viewModel.updateColorRegionRectFromDynamicKeyframes(at: targetSeconds)

        // Consume event so parent ScrollView does not move while seeking.
        return nil
    }

    private func setupPlayerObserver() {
        guard let player = player else { return }

        // Observer cada 0.1s en el AVPlayer (no en AVPlayerItem)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: DispatchQueue.main
        ) { time in
            onPlayerTimeChanged(time)
        }
    }

    private func removePlayerObserver() {
        if let observer = timeObserver, let player = player {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
    }

    private func onPlayerTimeChanged(_ time: CMTime) {
        guard let player = player else { return }
        let rate = player.rate
        let isPlayingNow = rate > 0.01

        if isPlayerPlaying != isPlayingNow {
            isPlayerPlaying = isPlayingNow
        }

        // Detectar PLAY (rate > 0)
        if rate > 0.01 {
            enforceTrimBoundsIfNeeded(for: player)
            updatePlayerRate(viewModel.speedPercent)
        }
    }

    private func updatePlayerRate(_ speedPercent: Double, allowStartPlayback: Bool = true) {
        guard let player = player else { return }

        let isPlaying = player.rate > 0.01
        if !allowStartPlayback && !isPlaying {
            return
        }

        let rate = Float(speedPercent / 100.0)  // 50% = 0.5x, 200% = 2.0x
        player.rate = rate
    }

    private func startLiveTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            updateLiveTime()
        }
    }

    private func stopLiveTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func updateLiveTime() {
        if let player = player {
            enforceTrimBoundsIfNeeded(for: player)
            if isSeekingToTrimBound { return }

            let isPlayingNow = player.rate > 0.01
            if isPlayerPlaying != isPlayingNow {
                isPlayerPlaying = isPlayingNow
            }

            if duration <= 0 {
                updateDuration(player)
            }

            let newTime = player.currentTime().seconds
            if !newTime.isNaN && newTime >= 0 {
                let timeChanged = abs(currentTime - newTime) > 0.01
                if timeChanged {
                    currentTime = newTime
                }
                if abs(viewModel.liveCurrentTime - newTime) > 0.01 {
                    viewModel.liveCurrentTime = newTime
                }
                if !isUserScrubbing {
                    let bounded = boundedPlaybackTime(newTime)
                    if abs(scrubPosition - bounded) > 0.01 {
                        scrubPosition = bounded
                    }
                }
                if timeChanged && !isUserScrubbing {
                    syncDynamicOverlays(at: newTime)
                }
            }
        }
    }

    @ViewBuilder
    private func sliderBackground(geo: GeometryProxy) -> some View {
        ZStack(alignment: .leading) {
            if duration > 0 && viewModel.trimSegments.count >= 2 {
                ForEach(viewModel.trimSegments) { segment in
                    TrimSegmentRectView(
                        segment: segment,
                        duration: duration,
                        geoWidth: geo.size.width,
                        isActive: viewModel.activeTrimSegmentID == segment.id
                    )
                }
            }
        }
    }

    private func sliderDragGesture(geoWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isPointerDragScrubbing {
                    isPointerDragScrubbing = true
                    startScrubbingSession()
                }

                let width = max(1.0, geoWidth)
                let clampedX = min(max(0.0, value.location.x), width)
                let progress = Double(clampedX / width)
                let range = sliderRange
                scrubPosition =
                    range.lowerBound
                    + (range.upperBound - range.lowerBound) * progress
            }
            .onEnded { _ in
                guard isPointerDragScrubbing else { return }
                isPointerDragScrubbing = false
                finishScrubbingSession()
            }
    }

    private func enforceTrimBoundsIfNeeded(for player: AVPlayer) {
        let currentSeconds = player.currentTime().seconds
        guard !currentSeconds.isNaN && !currentSeconds.isInfinite else { return }
        self.enforceTrimBoundsIfNeeded(time: currentSeconds, duration: self.duration, player: player)
    }

    private func enforceTrimBoundsIfNeeded(time: Double, duration: Double, player: AVPlayer) {
        if viewModel.loopEnabled || isSeekingToTrimBound { return }
        let segments = viewModel.trimSegments.sorted()
        if segments.count != 1 { return } // No limits
        
        let tolerance = 0.05
        
        var insideSeg: TrimSegment?
        var nextSeg: TrimSegment?
        for seg in segments {
            if time >= (seg.start - tolerance) && time <= (seg.end + tolerance) {
                insideSeg = seg
                break
            } else if seg.start > time {
                if nextSeg == nil || seg.start < nextSeg!.start {
                    nextSeg = seg
                }
            }
        }
        
        if insideSeg == nil {
            if let next = nextSeg {
                seekToTrimBound(player: player, seconds: next.start, keepPlaying: player.rate > 0.01)
            } else {
                player.pause()
            }
        } else if let end = insideSeg?.end, time > (end - 0.01) {
            // Reached the end of the current segment
            if let next = segments.first(where: { $0.start > end }) {
                seekToTrimBound(player: player, seconds: next.start, keepPlaying: player.rate > 0.01)
            } else {
                player.pause()
            }
        }
    }

    private func seekToTrimBound(player: AVPlayer, seconds: Double, keepPlaying: Bool) {
        isSeekingToTrimBound = true
        let boundedSeconds = boundedPlaybackTime(seconds)
        let target = CMTime(seconds: boundedSeconds, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async {
                if abs(self.currentTime - boundedSeconds) > 0.01 {
                    self.currentTime = boundedSeconds
                }
                if abs(self.scrubPosition - boundedSeconds) > 0.01 {
                    self.scrubPosition = boundedSeconds
                }
                if abs(self.viewModel.liveCurrentTime - boundedSeconds) > 0.01 {
                    self.viewModel.liveCurrentTime = boundedSeconds
                }
                self.syncDynamicOverlays(at: boundedSeconds)

                if keepPlaying {
                    self.updatePlayerRate(self.viewModel.speedPercent)
                    if !self.isPlayerPlaying { self.isPlayerPlaying = true }
                } else {
                    player.pause()
                    if self.isPlayerPlaying { self.isPlayerPlaying = false }
                }

                self.isSeekingToTrimBound = false
            }
        }
    }

    private func togglePlayback() {
        guard let player = player else { return }

        if player.rate > 0.01 {
            player.pause()
            isPlayerPlaying = false
            return
        }

        let currentSeconds = player.currentTime().seconds
        let bounds = playbackBounds
        if currentSeconds.isFinite && currentSeconds >= (bounds.upper - 0.02) {
            seekToTrimBound(player: player, seconds: bounds.lower, keepPlaying: true)
            return
        }

        updatePlayerRate(viewModel.speedPercent)
        isPlayerPlaying = true
    }

    private func toggleMute() {
        guard let player = player else { return }
        guard hasAudioInCurrentVideo else {
            player.isMuted = true
            isPlayerMuted = true
            return
        }
        player.isMuted.toggle()
        isPlayerMuted = player.isMuted
    }

    private func openFullscreen() {
        guard let player = player else { return }
        let controller = FullscreenPlayerWindowController(
            player: player,
            hasAudio: hasAudioInCurrentVideo,
            langManager: lang
        )
        controller.onSnapshot = { [self] in
            self.captureSnapshot()
        }
        controller.showFullscreen()
        self.fullscreenWindowController = controller
    }

    private func captureSnapshot() {
        guard let currentItem = player?.currentItem,
              let inputURL = videoInfo?.originalURL,
              let ffmpegPath = FFmpegConverter.shared.resolvedFFmpegPath() else { return }

        let time = currentItem.currentTime()
        let seconds = time.seconds.isFinite ? time.seconds : currentTime

        let outputDir = viewModel.outputDirectory.resolveURL()
        let originalBase = inputURL.deletingPathExtension().lastPathComponent
        let baseName = originalBase.isEmpty ? "snapshot" : originalBase
        let totalSec = max(0, Int(seconds))
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let s = totalSec % 60
        let ms = Int((seconds.truncatingRemainder(dividingBy: 1.0)) * 1000)
        let timeStr = String(format: "%02dh%02dm%02ds_%03d", h, m, s, ms)

        var destinationURL = outputDir.appendingPathComponent("\(baseName)_\(timeStr).png")
        var counter = 1
        while FileManager.default.fileExists(atPath: destinationURL.path) {
            destinationURL = outputDir.appendingPathComponent("\(baseName)_\(timeStr)_\(counter).png")
            counter += 1
        }

        let regionalSnapGraph: String? = {
            guard viewModel.colorAdjustments.regionEnabled, viewModel.colorAdjustments.hasColorChanges else {
                return nil
            }
            var snapAdjustments = viewModel.colorAdjustments
            if snapAdjustments.regionDynamicEnabled,
               !snapAdjustments.regionDynamicKeyframes.isEmpty,
               let size = videoInfo?.videoSize,
               let resolvedRect = CropDynamicKeyframe.interpolateNormalizedRect(
                   from: snapAdjustments.regionDynamicKeyframes,
                   at: seconds,
                   videoSize: size
               )
            {
                snapAdjustments.regionRect = resolvedRect
            }
            snapAdjustments.regionDynamicEnabled = false
            return snapAdjustments.toRegionalFFmpegFilterGraph(
                inputPad: "[0:v]",
                outputPad: "[v_snap]",
                colorInfo: videoInfo?.colorInfo
            )
        }()
        let snapshotColorFilter = regionalSnapGraph == nil
            ? viewModel.colorAdjustments.toFFmpegFilter(colorInfo: videoInfo?.colorInfo)
            : nil

        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpegPath)
            var args = [
                "-ss", String(format: "%.3f", seconds),
                "-i", inputURL.path
            ]
            if let regionalSnapGraph {
                args += ["-filter_complex", regionalSnapGraph, "-map", "[v_snap]"]
            } else if let snapshotColorFilter {
                args += ["-vf", snapshotColorFilter]
            }
            args += [
                "-vframes", "1",
                "-y",
                destinationURL.path
            ]
            process.arguments = args
            try? process.run()
            process.waitUntilExit()

            if FileManager.default.fileExists(atPath: destinationURL.path) {
                await MainActor.run {
                    NSSound(named: "Purr")?.play()
                    self.viewModel.statusMessage = "📸 \(destinationURL.lastPathComponent)"
                }
            }
        }
    }

    private func syncMuteButtonState() {
        guard let player = player else { return }
        if hasAudioInCurrentVideo {
            isPlayerMuted = player.isMuted
            return
        }
        player.isMuted = true
        isPlayerMuted = true
    }

    private func stepByFrame(direction: Int) {
        guard let player = player else { return }
        let fps = max(1.0, videoInfo?.frameRate ?? 30.0)
        let frameStep = 1.0 / fps
        let sourceTime = player.currentTime().seconds
        let base = sourceTime.isFinite ? sourceTime : currentTime
        seekToTrimBound(
            player: player, seconds: base + (frameStep * Double(direction)), keepPlaying: false)
    }

    private func handleScrubbingChanged(_ editing: Bool) {
        if editing {
            startScrubbingSession()
            return
        }

        guard !isPointerDragScrubbing else { return }
        finishScrubbingSession()
    }

    private func handleScrubPositionChanged(_ newValue: Double) {
        guard isUserScrubbing, let player = player else { return }
        let bounded = boundedPlaybackTime(newValue)
        let target = CMTime(seconds: bounded, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)

        if abs(currentTime - bounded) > 0.01 { currentTime = bounded }
        if abs(viewModel.liveCurrentTime - bounded) > 0.01 { viewModel.liveCurrentTime = bounded }
        syncDynamicOverlays(at: bounded)
    }

    private func currentOverlayTime() -> Double {
        if let playerTime = player?.currentTime().seconds, playerTime.isFinite {
            return max(0, playerTime)
        }
        return max(0, currentTime)
    }

    private func syncDynamicOverlays(at time: Double) {
        viewModel.updateCropRectFromDynamicKeyframes(at: time)
        viewModel.updateColorRegionRectFromDynamicKeyframes(at: time)
    }

    private func startScrubbingSession() {
        guard let player = player else { return }
        guard !isUserScrubbing else { return }

        isUserScrubbing = true
        wasPlayingBeforeScrub = player.rate > 0.01
        player.pause()
        isPlayerPlaying = false
    }

    private func finishScrubbingSession() {
        guard let player = player else { return }
        guard isUserScrubbing else { return }

        isUserScrubbing = false
        let keepPlaying = wasPlayingBeforeScrub
        wasPlayingBeforeScrub = false
        seekToTrimBound(player: player, seconds: scrubPosition, keepPlaying: keepPlaying)
    }

    private var playbackBounds: (lower: Double, upper: Double) {
        if viewModel.trimSegments.count != 1 {
           return (lower: 0.0, upper: duration > 0 ? duration : 0.0)
        }
        let lower = viewModel.trimSegments.map { $0.start }.min() ?? 0.0
        let upper = viewModel.trimSegments.map { $0.end }.max() ?? (duration > 0 ? duration : lower)
        return (lower: lower, upper: upper)
    }

    private var sliderRange: ClosedRange<Double> {
        let bounds = playbackBounds
        let upper = max(bounds.upper, bounds.lower + 0.01)
        return bounds.lower...upper
    }

    private func boundedPlaybackTime(_ seconds: Double) -> Double {
        let bounds = playbackBounds
        return min(max(seconds, bounds.lower), bounds.upper)
    }

    private func updateDuration(_ player: AVPlayer?) {
        guard let player else { return }

        let resolvedDuration = resolvedDurationSeconds(player: player)
        guard resolvedDuration > 0 else {
            loadAssetDurationIfNeeded(from: player)
            return
        }

        self.duration = resolvedDuration
        let boundedCurrent = boundedPlaybackTime(currentTime)
        self.currentTime = boundedCurrent
        self.scrubPosition = boundedCurrent
    }

    private func resolvedDurationSeconds(player: AVPlayer) -> Double {
        if let itemDuration = player.currentItem?.duration.seconds,
            itemDuration.isFinite,
            itemDuration > 0
        {
            return itemDuration
        }

        if let infoDuration = videoInfo?.duration,
            infoDuration.isFinite,
            infoDuration > 0
        {
            return infoDuration
        }

        return 0
    }

    private func loadAssetDurationIfNeeded(from player: AVPlayer) {
        guard !isLoadingAssetDuration else { return }
        guard let asset = player.currentItem?.asset else { return }

        isLoadingAssetDuration = true
        Task { [asset] in
            let loadedDuration = try? await asset.load(.duration)
            let seconds = loadedDuration?.seconds ?? 0
            await MainActor.run {
                self.isLoadingAssetDuration = false
                guard seconds.isFinite, seconds > 0 else { return }

                self.duration = seconds
                let boundedCurrent = self.boundedPlaybackTime(self.currentTime)
                self.currentTime = boundedCurrent
                self.scrubPosition = boundedCurrent
            }
        }
    }

    private func formatTime(_ time: Double) -> String {
        let minutes = Int(time) / 60
        let seconds = Int(time) % 60
        let ms = Int((time * 100).truncatingRemainder(dividingBy: 100))
        return String(format: "%d:%02d.%02d", minutes, seconds, ms)
    }

    private func applyVideoFilters() {
        colorFilterWorkItem?.cancel()
        colorFilterGeneration += 1
        let generation = colorFilterGeneration

        guard let player = player,
            let playerItem = player.currentItem
        else { return }

        let adjustments = viewModel.colorAdjustments
        let colorInfo = videoInfo?.colorInfo

        if !adjustments.hasColorChanges {
            playerItem.videoComposition = nil
            return
        }

        let workItem = DispatchWorkItem { [weak playerItem] in
            guard let playerItem, self.colorFilterGeneration == generation else { return }

            let asset = playerItem.asset
            AVVideoComposition.videoComposition(
                with: asset,
                applyingCIFiltersWithHandler: { request in
                    let outputImage = adjustments.applying(
                        to: request.sourceImage,
                        atTime: request.compositionTime.seconds,
                        colorInfo: colorInfo
                    )
                    request.finish(with: outputImage, context: nil)
                }
            ) { composition, _ in
                DispatchQueue.main.async {
                    guard self.colorFilterGeneration == generation else { return }
                    playerItem.videoComposition = composition
                }
            }
        }
        colorFilterWorkItem = workItem
        // Coalesce rapid slider drags to avoid rebuilding AVVideoComposition on every pixel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: workItem)
    }
}

private struct DynamicSpeedOverlayView: View {
    @EnvironmentObject var lang: LanguageManager

    let points: [SpeedMapPoint]
    let bounds: (start: Double, end: Double)
    let currentTime: Double
    let fallbackEnd: Double
    let onAddPoint: (Double, Double) -> Void
    let onUpdatePoint: (Double, Double) -> Void
    let onDeletePoint: (Double) -> Void
    let onReplaceAllPoints: ([SpeedMapPoint]) -> Void

    @State private var draggingPointTime: Double? = nil
    @State private var dragInitialPoints: [SpeedMapPoint]? = nil

    private let overlayHeight: CGFloat = 150

    private var sortedPoints: [SpeedMapPoint] {
        points.sorted { $0.time < $1.time }
    }

    private var effectiveBounds: (start: Double, end: Double) {
        if bounds.end > bounds.start {
            return bounds
        }
        let fallback = max(bounds.start + 0.001, fallbackEnd)
        return (start: bounds.start, end: fallback)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(lang.t("dynamic_speed.title"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                Text("\(lang.t("dynamic_speed.points")): \(sortedPoints.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
            }

            GeometryReader { geo in
                let width = max(1.0, geo.size.width)
                let height = max(1.0, geo.size.height)

                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.45))
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.white.opacity(0.2), lineWidth: 1)

                    gridPath(width: width, height: height)
                        .stroke(Color.white.opacity(0.15), lineWidth: 0.6)

                    if sortedPoints.count >= 2 {
                        areaPath(points: sortedPoints, width: width, height: height)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.accentColor.opacity(0.26),
                                        Color.accentColor.opacity(0.08),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        linePath(points: sortedPoints, width: width, height: height)
                            .stroke(
                                Color.accentColor.opacity(0.95), style: StrokeStyle(lineWidth: 2))
                    }

                    currentTimeLine(width: width, height: height)
                        .stroke(Color.yellow.opacity(0.95), lineWidth: 1.1)

                    axisLabels

                    ForEach(Array(sortedPoints.enumerated()), id: \.offset) { _, point in
                        let pointX = xPosition(for: point.time, width: width)
                        let pointY = yPosition(forSpeedPercent: point.speed * 100.0, height: height)

                        let labelHalfWidth: CGFloat = draggingPointTime == point.time ? 35 : 25
                        VStack(spacing: 2) {
                            Text(speedLabel(point.speed))
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(.pink.opacity(0.95))
                            Text("t:\(timeLabel(point.time))")
                                .font(.system(size: 8, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.8))
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.4))
                        .cornerRadius(4)
                        .scaleEffect(draggingPointTime == point.time ? 1.5 : 1.0)
                        .position(
                            x: max(labelHalfWidth, min(width - labelHalfWidth, pointX)),
                            y: max(10, min(height - 10, pointY - (draggingPointTime == point.time ? 28 : 18)))
                        )
                        .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.6), value: draggingPointTime)
                        .allowsHitTesting(false)
                        .zIndex(draggingPointTime == point.time ? 1 : 0)

                        Circle()
                            .fill(Color.pink.opacity(0.95))
                            .frame(width: 10, height: 10)
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.9), lineWidth: 1)
                            )
                            .scaleEffect(draggingPointTime == point.time ? 2.0 : 1.0)
                            .position(x: pointX, y: pointY)
                            .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.6), value: draggingPointTime)
                            .zIndex(draggingPointTime == point.time ? 1 : 0)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        if draggingPointTime != point.time {
                                            draggingPointTime = point.time
                                        }
                                        let newSpeedPercent = speedPercent(
                                            forY: value.location.y, height: height)
                                        onUpdatePoint(point.time, newSpeedPercent)
                                    }
                                    .onEnded { _ in
                                        draggingPointTime = nil
                                    }
                            )
                            .simultaneousGesture(
                                TapGesture(count: 1)
                                    .onEnded {
                                        guard isSecondaryClickEvent() else { return }
                                        onDeletePoint(point.time)
                                    }
                            )
                            .contextMenu {
                                Button(lang.t("dynamic_speed.delete_point")) {
                                    onDeletePoint(point.time)
                                }
                            }
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            if isSecondaryClickEvent() {
                                return
                            }
                            let time = timeForX(value.location.x, width: width)
                            let speedPercent = speedPercent(forY: value.location.y, height: height)
                            onAddPoint(time, speedPercent)
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 5)
                        .onChanged { value in
                            guard draggingPointTime == nil else { return }
                            if dragInitialPoints == nil {
                                dragInitialPoints = points
                            }
                            guard let initials = dragInitialPoints else { return }
                            let deltaSpeed = -Double(value.translation.height / height) * 100.0
                            let newPoints = initials.map { pt -> SpeedMapPoint in
                                let newSpeedPercent = min(max((pt.speed * 100.0) + deltaSpeed, 1.0), 100.0)
                                return SpeedMapPoint(time: pt.time, speed: newSpeedPercent / 100.0)
                            }
                            onReplaceAllPoints(newPoints)
                        }
                        .onEnded { _ in
                            dragInitialPoints = nil
                        }
                )
            }
            .frame(height: overlayHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var axisLabels: some View {
        VStack {
            HStack {
                Text("100%")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
                Spacer()
            }
            Spacer()
            HStack {
                Text("1%")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
                Spacer()
            }
        }
        .padding(6)
        .allowsHitTesting(false)
    }

    private func gridPath(width: CGFloat, height: CGFloat) -> Path {
        var path = Path()
        let rows = 8
        let columns = 16

        for row in 0...rows {
            let y = (CGFloat(row) / CGFloat(rows)) * height
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: width, y: y))
        }

        for column in 0...columns {
            let x = (CGFloat(column) / CGFloat(columns)) * width
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: height))
        }

        return path
    }

    private func areaPath(points: [SpeedMapPoint], width: CGFloat, height: CGFloat) -> Path {
        guard let first = points.first else { return Path() }
        var path = Path()

        path.move(to: CGPoint(x: xPosition(for: first.time, width: width), y: height))
        path.addLine(
            to: CGPoint(
                x: xPosition(for: first.time, width: width),
                y: yPosition(forSpeedPercent: first.speed * 100.0, height: height)
            ))

        for point in points.dropFirst() {
            path.addLine(
                to: CGPoint(
                    x: xPosition(for: point.time, width: width),
                    y: yPosition(forSpeedPercent: point.speed * 100.0, height: height)
                ))
        }

        if let last = points.last {
            path.addLine(to: CGPoint(x: xPosition(for: last.time, width: width), y: height))
        }
        path.closeSubpath()

        return path
    }

    private func linePath(points: [SpeedMapPoint], width: CGFloat, height: CGFloat) -> Path {
        guard let first = points.first else { return Path() }
        var path = Path()
        path.move(
            to: CGPoint(
                x: xPosition(for: first.time, width: width),
                y: yPosition(forSpeedPercent: first.speed * 100.0, height: height)
            ))

        for point in points.dropFirst() {
            path.addLine(
                to: CGPoint(
                    x: xPosition(for: point.time, width: width),
                    y: yPosition(forSpeedPercent: point.speed * 100.0, height: height)
                ))
        }

        return path
    }

    private func currentTimeLine(width: CGFloat, height: CGFloat) -> Path {
        var path = Path()
        let x = xPosition(for: currentTime, width: width)
        path.move(to: CGPoint(x: x, y: 0))
        path.addLine(to: CGPoint(x: x, y: height))
        return path
    }

    private func xPosition(for time: Double, width: CGFloat) -> CGFloat {
        let range = max(0.000001, effectiveBounds.end - effectiveBounds.start)
        let progress = min(max((time - effectiveBounds.start) / range, 0.0), 1.0)
        return CGFloat(progress) * width
    }

    private func yPosition(forSpeedPercent speedPercent: Double, height: CGFloat) -> CGFloat {
        let clamped = min(max(speedPercent, 1.0), 100.0)
        let progress = 1.0 - (clamped / 100.0)
        return CGFloat(progress) * height
    }

    private func timeForX(_ x: CGFloat, width: CGFloat) -> Double {
        let range = max(0.000001, effectiveBounds.end - effectiveBounds.start)
        let clampedX = min(max(0.0, x), width)
        let progress = Double(clampedX / width)
        return effectiveBounds.start + (range * progress)
    }

    private func speedPercent(forY y: CGFloat, height: CGFloat) -> Double {
        let clampedY = min(max(0.0, y), height)
        let progress = 1.0 - Double(clampedY / height)
        return min(max(progress * 100.0, 1.0), 100.0)
    }

    private func speedLabel(_ speed: Double) -> String {
        String(format: "S:%.2f", speed)
    }

    private func timeLabel(_ time: Double) -> String {
        String(format: "%.2f", time)
    }

    private func isSecondaryClickEvent() -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        switch event.type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
            return true
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
            return event.modifierFlags.contains(.control)
        default:
            return event.buttonNumber == 1
        }
    }
}

struct PlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> PlayerSurfaceNSView {
        let view = PlayerSurfaceNSView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: PlayerSurfaceNSView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
            nsView.resetZoom()
        }
        nsView.onDoubleClick = onDoubleClick
    }
}

final class PlayerSurfaceNSView: NSView {
    let playerLayer = AVPlayerLayer()
    var onDoubleClick: (() -> Void)? = nil
    private var zoomScale: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private var dragStart: CGPoint?
    private var panStart: CGPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func layout() {
        super.layout()
        if zoomScale <= 1.001 {
            playerLayer.frame = bounds
        }
        updateTransform()
    }

    override func magnify(with event: NSEvent) {
        let newScale = min(max(zoomScale + event.magnification, 1.0), 5.0)
        zoomScale = newScale
        if zoomScale <= 1.001 {
            zoomScale = 1.0
            panOffset = .zero
        } else {
            clampPan()
        }
        updateTransform()
    }

    override func smartMagnify(with event: NSEvent) {
        if zoomScale > 1.01 {
            resetZoom()
        } else {
            zoomScale = 2.0
            clampPan()
            updateTransform()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            if zoomScale > 1.01 {
                resetZoom()
            } else {
                onDoubleClick?()
            }
            return
        }
        if zoomScale > 1.01 {
            dragStart = convert(event.locationInWindow, from: nil)
            panStart = panOffset
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard zoomScale > 1.01, let start = dragStart else {
            super.mouseDragged(with: event)
            return
        }
        let current = convert(event.locationInWindow, from: nil)
        panOffset = CGPoint(x: panStart.x + (current.x - start.x), y: panStart.y + (current.y - start.y))
        clampPan()
        updateTransform()
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        super.mouseUp(with: event)
    }

    func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
        updateTransform()
    }

    private func clampPan() {
        let maxPanX = max(0, (zoomScale - 1.0) * bounds.width / 2.0)
        let maxPanY = max(0, (zoomScale - 1.0) * bounds.height / 2.0)
        panOffset.x = min(max(panOffset.x, -maxPanX), maxPanX)
        panOffset.y = min(max(panOffset.y, -maxPanY), maxPanY)
    }

    private func updateTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if zoomScale <= 1.001 {
            playerLayer.transform = CATransform3DIdentity
        } else {
            let s = CATransform3DMakeScale(zoomScale, zoomScale, 1.0)
            let t = CATransform3DMakeTranslation(panOffset.x, panOffset.y, 0)
            playerLayer.transform = CATransform3DConcat(s, t)
        }
        CATransaction.commit()
    }
}

// MARK: - Fullscreen Player

final class FullscreenPlayerWindowController: NSObject {
    private var window: NSWindow?
    private var playerLayer: AVPlayerLayer?
    private var liveTimer: Timer?
    private var controlsTimer: Timer?
    private var scrollEndTimer: Timer?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var controlsView: NSView?
    private var slider: NSSlider?
    private var timeLabel: NSTextField?
    private var isScrubbing = false
    private var wasPlayingBeforeScrub = false
    private let player: AVPlayer
    private let hasAudio: Bool
    private var isClosed = false
    var onSnapshot: (() -> Void)? = nil
    private var zoomScale: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private var dragStart: CGPoint?
    private var panStart: CGPoint = .zero

    init(player: AVPlayer, hasAudio: Bool, langManager: LanguageManager) {
        self.player = player
        self.hasAudio = hasAudio
        super.init()
    }

    func showFullscreen() {
        guard let screen = NSScreen.main else { return }

        let win = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.level = .screenSaver
        win.isOpaque = true
        win.backgroundColor = .black
        win.hasShadow = false
        win.ignoresMouseEvents = false
        win.acceptsMouseMovedEvents = true
        win.collectionBehavior = [.stationary, .ignoresCycle]

        let playerLayer = AVPlayerLayer()
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        playerLayer.frame = NSRect(origin: .zero, size: screen.frame.size)
        self.playerLayer = playerLayer

        let containerView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.black.cgColor
        containerView.layer?.masksToBounds = true
        containerView.layer?.addSublayer(playerLayer)

        let barWidth = min(720, screen.frame.size.width - 80)
        let barHeight: CGFloat = 40
        let bar = NSView(
            frame: NSRect(
                x: (screen.frame.size.width - barWidth) / 2,
                y: 36,
                width: barWidth,
                height: barHeight
            )
        )
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        bar.layer?.cornerRadius = 12
        bar.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]

        let slider = NSSlider(value: 0, minValue: 0, maxValue: 1.0, target: self, action: #selector(sliderMoved(_:)))
        slider.isContinuous = true
        slider.controlSize = .small
        slider.frame = NSRect(x: 16, y: (barHeight - 20) / 2, width: barWidth - 32 - 110, height: 20)
        slider.autoresizingMask = [.width]
        bar.addSubview(slider)

        let timeLabel = NSTextField(labelWithString: "00:00 / 00:00")
        timeLabel.alignment = .right
        timeLabel.textColor = .white
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        timeLabel.frame = NSRect(x: barWidth - 110 - 16, y: (barHeight - 16) / 2, width: 110, height: 16)
        timeLabel.autoresizingMask = [.minXMargin]
        bar.addSubview(timeLabel)

        containerView.addSubview(bar)
        self.controlsView = bar
        self.slider = slider
        self.timeLabel = timeLabel

        win.contentView = containerView
        win.makeKeyAndOrderFront(nil)

        self.window = win

        installKeyMonitor()
        installMouseMonitor()
        startLiveTimer()
        showControls()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true

        liveTimer?.invalidate()
        liveTimer = nil
        controlsTimer?.invalidate()
        controlsTimer = nil
        scrollEndTimer?.invalidate()
        scrollEndTimer = nil

        resetZoom()
        playerLayer = nil

        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }

        NSCursor.unhide()

        controlsView?.removeFromSuperview()
        controlsView = nil
        slider = nil
        timeLabel = nil

        window?.orderOut(nil)
        window = nil
    }

    private func togglePlayback() {
        if player.rate > 0.01 {
            player.pause()
        } else {
            player.play()
        }
    }

    private func toggleMute() {
        guard hasAudio else { return }
        player.isMuted.toggle()
    }

    private func stepFrame(direction: Int) {
        let fps = 30.0
        let frameStep = 1.0 / fps
        let current = player.currentTime().seconds
        let base = current.isFinite ? current : 0
        let dur = player.currentItem?.duration.seconds ?? 0
        let target = min(max(base + frameStep * Double(direction), 0), dur > 0 ? dur : .greatestFiniteMagnitude)
        let time = CMTime(seconds: target, preferredTimescale: 600)
        player.pause()
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.isClosed else { return event }
            switch event.keyCode {
            case 53: // ESC
                self.close()
                return nil
            case 49: // Space
                self.togglePlayback()
                self.showControls()
                return nil
            case 123: // Left arrow
                self.stepFrame(direction: -1)
                self.showControls()
                return nil
            case 124: // Right arrow
                self.stepFrame(direction: 1)
                self.showControls()
                return nil
            default:
                if event.charactersIgnoringModifiers?.lowercased() == "m" {
                    self.toggleMute()
                    self.showControls()
                    return nil
                }
                if event.charactersIgnoringModifiers?.lowercased() == "e" {
                    self.onSnapshot?()
                    return nil
                }
                if event.charactersIgnoringModifiers?.lowercased() == "f" {
                    self.close()
                    return nil
                }
                if event.charactersIgnoringModifiers == "0" {
                    self.resetZoom()
                    return nil
                }
                return event
            }
        }
    }

    private func installMouseMonitor() {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .scrollWheel, .magnify, .smartMagnify]
        ) { [weak self] event in
            guard let self, !self.isClosed else { return event }

            if event.type == .magnify {
                self.handleMagnify(delta: event.magnification)
                self.showControls()
                return nil
            }

            if event.type == .smartMagnify {
                if self.zoomScale > 1.01 {
                    self.resetZoom()
                } else {
                    self.setZoom(2.0)
                }
                self.showControls()
                return nil
            }

            if event.type == .scrollWheel {
                self.handleScrollWheel(event)
                return nil
            }

            if event.type == .leftMouseDown {
                if let controls = self.controlsView, controls.alphaValue > 0.1 {
                    let point = controls.convert(event.locationInWindow, from: nil)
                    if controls.bounds.contains(point) {
                        self.showControls()
                        return event
                    }
                }
                if event.clickCount == 2 {
                    if self.zoomScale > 1.01 {
                        self.resetZoom()
                        return nil
                    }
                    self.close()
                    return nil
                }
                if self.zoomScale > 1.01 {
                    self.dragStart = event.locationInWindow
                    self.panStart = self.panOffset
                }
            } else if event.type == .leftMouseDragged {
                if self.zoomScale > 1.01, let start = self.dragStart {
                    let current = event.locationInWindow
                    self.panOffset = CGPoint(x: self.panStart.x + (current.x - start.x), y: self.panStart.y + (current.y - start.y))
                    self.clampPan()
                    self.updateTransform()
                    return nil
                }
            } else if event.type == .leftMouseUp {
                self.dragStart = nil
                if self.isScrubbing {
                    self.isScrubbing = false
                    if self.wasPlayingBeforeScrub {
                        self.player.play()
                    }
                }
            }
            self.showControls()
            return event
        }
    }

    private func handleScrollWheel(_ event: NSEvent) {
        guard let item = player.currentItem else { return }
        let duration = item.duration.seconds
        guard duration.isFinite && duration > 0 else { return }

        let dominantDelta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX
            : event.scrollingDeltaY

        if abs(dominantDelta) < 0.0001 { return }

        let fps = 30.0
        let frameStep = 1.0 / fps
        let sensitivity = event.hasPreciseScrollingDeltas ? 2.0 : 4.0
        let deltaSeconds = -Double(dominantDelta) * frameStep * sensitivity

        if !isScrubbing {
            isScrubbing = true
            wasPlayingBeforeScrub = player.rate > 0.01
            player.pause()
        }

        let current = player.currentTime().seconds
        let baseTime = current.isFinite ? current : (slider?.doubleValue ?? 0)
        let targetSeconds = min(max(baseTime + deltaSeconds, 0), duration)

        let time = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)

        slider?.doubleValue = targetSeconds
        updateTimeText(current: targetSeconds, duration: duration)
        showControls()

        scrollEndTimer?.invalidate()
        scrollEndTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self, !self.isClosed else { return }
            self.isScrubbing = false
            if self.wasPlayingBeforeScrub {
                self.player.play()
            }
            self.scheduleHideControls()
        }
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        if !isScrubbing {
            isScrubbing = true
            wasPlayingBeforeScrub = player.rate > 0.01
            player.pause()
        }
        let target = sender.doubleValue
        let time = CMTime(seconds: target, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        let dur = player.currentItem?.duration.seconds ?? 0
        updateTimeText(current: target, duration: dur > 0 ? dur : target)
        showControls()
    }

    private func startLiveTimer() {
        liveTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, !self.isClosed else { return }
            if self.zoomScale <= 1.001 {
                if let layer = self.playerLayer,
                   let frame = self.window?.contentView?.bounds {
                    if layer.frame != frame {
                        layer.frame = frame
                    }
                }
            }
            self.syncProgress()
        }
    }

    private func handleMagnify(delta: CGFloat) {
        let newScale = min(max(zoomScale + delta, 1.0), 5.0)
        zoomScale = newScale
        if zoomScale <= 1.001 {
            zoomScale = 1.0
            panOffset = .zero
        } else {
            clampPan()
        }
        updateTransform()
    }

    private func setZoom(_ scale: CGFloat) {
        zoomScale = min(max(scale, 1.0), 5.0)
        if zoomScale <= 1.001 {
            panOffset = .zero
        } else {
            clampPan()
        }
        updateTransform()
    }

    private func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
        updateTransform()
    }

    private func clampPan() {
        guard let win = window else { return }
        let maxPanX = max(0, (zoomScale - 1.0) * win.frame.width / 2.0)
        let maxPanY = max(0, (zoomScale - 1.0) * win.frame.height / 2.0)
        panOffset.x = min(max(panOffset.x, -maxPanX), maxPanX)
        panOffset.y = min(max(panOffset.y, -maxPanY), maxPanY)
    }

    private func updateTransform() {
        guard let layer = playerLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if zoomScale <= 1.001 {
            layer.transform = CATransform3DIdentity
        } else {
            let s = CATransform3DMakeScale(zoomScale, zoomScale, 1.0)
            let t = CATransform3DMakeTranslation(panOffset.x, panOffset.y, 0)
            layer.transform = CATransform3DConcat(s, t)
        }
        CATransaction.commit()
    }

    private func syncProgress() {
        guard !isScrubbing, let item = player.currentItem else { return }
        let duration = item.duration.seconds
        guard duration.isFinite && duration > 0 else { return }

        let current = player.currentTime().seconds
        let validCurrent = current.isFinite ? current : 0

        slider?.maxValue = duration
        slider?.doubleValue = min(max(validCurrent, 0), duration)
        updateTimeText(current: validCurrent, duration: duration)
    }

    private func updateTimeText(current: Double, duration: Double) {
        timeLabel?.stringValue = "\(formatSeconds(current)) / \(formatSeconds(duration))"
    }

    private func formatSeconds(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func showControls() {
        NSCursor.unhide()
        controlsView?.animator().alphaValue = 1.0
        scheduleHideControls()
    }

    private func scheduleHideControls() {
        controlsTimer?.invalidate()
        controlsTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            guard let self, !self.isClosed, !self.isScrubbing else { return }
            NSCursor.hide()
            self.controlsView?.animator().alphaValue = 0.0
        }
    }

    deinit {
        close()
    }
}

struct TrimSegmentRectView: View {
    let segment: TrimSegment
    let duration: Double
    let geoWidth: CGFloat
    let isActive: Bool

    var body: some View {
        let segWidth = max(0, CGFloat((segment.end - segment.start) / duration) * geoWidth)
        let segOffset = CGFloat(segment.start / duration) * geoWidth
        
        Rectangle()
            .fill(isActive ? Color.accentColor.opacity(0.4) : Color.blue.opacity(0.2))
            .cornerRadius(2)
            .frame(width: segWidth, height: 4)
            .offset(x: segOffset)
    }
}
