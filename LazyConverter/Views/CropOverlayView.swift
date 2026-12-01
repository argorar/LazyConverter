//
//  CropOverlayView.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 29/12/25.
//

import SwiftUI
import AppKit

struct CropOverlayView: View {
    @Binding var cropRect: CGRect
    var isDraggingCrop: Binding<Bool>? = nil
    @Binding var trackerPivot: CGPoint
    @Binding var trackerScale: CGFloat
    let videoSize: CGSize
    let playerFrame: CGRect
    let showTrackerTarget: Bool
    let lockedAspectRatio: CGFloat?
    var dimOutside: Bool = true
    var borderColor: Color = .white
    let onCropDragged: ((CGRect) -> Void)?

    enum Corner { case topLeft, topRight, bottomLeft, bottomRight, body }
    
    private var arrowStep: CGFloat {
        let pixelsPerStep: CGFloat = 5  // Mover 5px por cada tecla
        return pixelsPerStep / videoSize.width  // Normalizado a 0-1
    }
    
    @GestureState private var dragOffset: CGSize = .zero
    @State private var baseCropRect: CGRect = .zero
    @State private var isDragging = false
    @State private var isDraggingTrackerPivot = false
    @State private var trackerPivotStart: CGPoint = .zero
    @State private var commandKeyMonitor: Any?
    @State private var isCommandPressed = false
    @State private var hoverLocation: CGPoint?
    @State private var lastTrackerPixelRect: CGRect = .zero
    @State private var isPivotCursorVisible = false
    @State private var pinchBaseScale: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let videoFrame = calculateVideoFrame(videoSize: videoSize, playerFrame: playerFrame)
            let cropPixelRect = CGRect(
                x: cropRect.origin.x * videoFrame.width + videoFrame.minX,
                y: cropRect.origin.y * videoFrame.height + videoFrame.minY,
                width: cropRect.size.width * videoFrame.width,
                height: cropRect.size.height * videoFrame.height
            )
            let trackerTarget = CropTrackerTarget.normalizedTargetRect(
                in: cropRect,
                videoSize: videoSize,
                pivot: trackerPivot,
                scale: trackerScale
            )
            let trackerPixelRect = CGRect(
                x: trackerTarget.origin.x * videoFrame.width + videoFrame.minX,
                y: trackerTarget.origin.y * videoFrame.height + videoFrame.minY,
                width: trackerTarget.size.width * videoFrame.width,
                height: trackerTarget.size.height * videoFrame.height
            )

            ZStack {
                if dimOutside {
                    // Fondo oscuro SOLO en área del video, con hueco transparente en el recorte
                    Rectangle()
                        .fill(Color.black.opacity(0.4))
                        .frame(width: videoFrame.width, height: videoFrame.height)
                        .position(x: videoFrame.midX, y: videoFrame.midY)
                        .overlay(
                            Rectangle()
                                .fill(Color.black)
                                .frame(width: cropPixelRect.width, height: cropPixelRect.height)
                                .position(x: cropPixelRect.midX, y: cropPixelRect.midY)
                                .blendMode(.destinationOut)
                        )
                        .compositingGroup()
                        .allowsHitTesting(false)
                }

                // Borde del área
                Rectangle()
                    .stroke(borderColor, lineWidth: 2)
                    .frame(width: cropPixelRect.width, height: cropPixelRect.height)
                    .position(x: cropPixelRect.midX, y: cropPixelRect.midY)
                    .allowsHitTesting(false)

                if showTrackerTarget {
                    Rectangle()
                        .fill(Color.red.opacity(0.18))
                        .frame(width: trackerPixelRect.width, height: trackerPixelRect.height)
                        .position(x: trackerPixelRect.midX, y: trackerPixelRect.midY)
                        .overlay(
                            Rectangle()
                                .stroke(Color.red, lineWidth: 2)
                        )
                        .allowsHitTesting(false)
                }

                // Handles
                handleView(corner: .topLeft, rect: cropPixelRect, videoFrame: videoFrame)
                handleView(corner: .topRight, rect: cropPixelRect, videoFrame: videoFrame)
                handleView(corner: .bottomLeft, rect: cropPixelRect, videoFrame: videoFrame)
                handleView(corner: .bottomRight, rect: cropPixelRect, videoFrame: videoFrame)

                // Cuerpo draggable
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .frame(width: cropPixelRect.width - 8, height: cropPixelRect.height - 8)
                    .position(x: cropPixelRect.midX, y: cropPixelRect.midY)
                    .gesture(dragGesture(corner: .body, videoFrame: videoFrame))
                
                // Texto con dimensiones en píxeles
                VStack(spacing: 2) {
                    Text("\((Int(cropRect.width * videoSize.width) / 2) * 2) × \((Int(cropRect.height * videoSize.height) / 2) * 2)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(4)
                }
                .position(x: cropPixelRect.midX, y: cropPixelRect.minY - 20)
                .allowsHitTesting(false)
            }
            .simultaneousGesture(
                trackerPivotDragGesture(videoFrame: videoFrame, trackerPixelRect: trackerPixelRect)
            )
            .simultaneousGesture(
                trackerPinchGesture()
            )
            .focusable(true)
            .focusEffectDisabled()
            .onAppear {
                baseCropRect = cropRect
                lastTrackerPixelRect = trackerPixelRect
                isCommandPressed = NSEvent.modifierFlags.contains(.command)
                installCommandKeyMonitor()
                updatePivotCursor()
            }
            .onDisappear {
                removeCommandKeyMonitor()
                hidePivotCursorIfNeeded()
            }
            .onChange(of: cropRect) { oldValue, newValue in
                if !isDragging {
                    baseCropRect = newValue
                }
            }
            .onChange(of: trackerPixelRect) { _, newValue in
                lastTrackerPixelRect = newValue
                updatePivotCursor()
            }
            .onChange(of: showTrackerTarget) { _, _ in
                updatePivotCursor()
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                case .ended:
                    hoverLocation = nil
                }
                updatePivotCursor()
            }
            .onKeyPress { key in
                guard key.modifiers.contains(.shift) else { return .ignored }
                switch key.key {
                case .leftArrow:
                    moveBy(dx: -arrowStep, dy: 0)
                    return .handled
                case .rightArrow:
                    moveBy(dx: arrowStep, dy: 0)
                    return .handled
                case .upArrow:
                    moveBy(dx: 0, dy: -arrowStep)
                    return .handled
                case .downArrow:
                    moveBy(dx: 0, dy: arrowStep)
                    return .handled
                default:
                    return .ignored
                }
            }
        }
    }

    private func calculateVideoFrame(videoSize: CGSize, playerFrame: CGRect) -> CGRect {
        let videoAspect = videoSize.width / videoSize.height
        let playerAspect = playerFrame.width / playerFrame.height
        
        let width, height: CGFloat
        if videoAspect > playerAspect {
            width = playerFrame.width
            height = width / videoAspect
        } else {
            height = playerFrame.height
            width = height * videoAspect
        }
        
        let x = (playerFrame.width - width) / 2
        let y = (playerFrame.height - height) / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }

    @ViewBuilder
    private func handleView(corner: Corner, rect: CGRect, videoFrame: CGRect) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 18, height: 18)
            .overlay(
                Circle()
                    .stroke(Color.black.opacity(0.3), lineWidth: 1)
            )
            .position(cornerPosition(corner: corner, rect: rect))
            .gesture(dragGesture(corner: corner, videoFrame: videoFrame))
    }

    private func cornerPosition(corner: Corner, rect: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .body: return .zero
        }
    }

    private func dragGesture(corner: Corner, videoFrame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragOffset) { value, state, _ in
                state = value.translation
            }
            .onChanged { value in
                guard !NSEvent.modifierFlags.contains(.command) else { return }
                isDragging = true
                isDraggingCrop?.wrappedValue = true
                
                let dxNorm = value.translation.width / videoFrame.width
                let dyNorm = value.translation.height / videoFrame.height
                
                handleDrag(
                    corner: corner,
                    dxNorm: dxNorm,
                    dyNorm: dyNorm,
                    baseRect: baseCropRect,
                    videoSize: videoSize
                )
            }
            .onEnded { _ in
                guard !NSEvent.modifierFlags.contains(.command) else {
                    isDragging = false
                    isDraggingCrop?.wrappedValue = false
                    return
                }
                baseCropRect = cropRect
                isDragging = false
                isDraggingCrop?.wrappedValue = false
            }
    }

    private func moveBy(dx: CGFloat, dy: CGFloat) {
        var rect = cropRect
        rect.origin.x = max(0, min(1 - rect.size.width, rect.origin.x + dx))
        rect.origin.y = max(0, min(1 - rect.size.height, rect.origin.y + dy))
        DispatchQueue.main.async {
            cropRect = rect
            baseCropRect = rect
            onCropDragged?(rect)
        }
    }

    private func handleDrag(corner: Corner, dxNorm: CGFloat, dyNorm: CGFloat, baseRect: CGRect, videoSize: CGSize) {
        var rect = baseRect
        
        let minPixels: CGFloat = 64
        let minSizeW = minPixels / videoSize.width
        let minSizeH = minPixels / videoSize.height
        if let lockedAspectRatio, lockedAspectRatio > 0, corner != .body {
            rect = resizeWithLockedAspectRatio(
                corner: corner,
                dxNorm: dxNorm,
                dyNorm: dyNorm,
                baseRect: baseRect,
                minSizeW: minSizeW,
                minSizeH: minSizeH,
                aspectRatio: lockedAspectRatio
            )

            rect.origin.x = max(0, min(1 - rect.size.width, rect.origin.x))
            rect.origin.y = max(0, min(1 - rect.size.height, rect.origin.y))
            rect.size.width = max(minSizeW, min(1 - rect.origin.x, rect.size.width))
            rect.size.height = max(minSizeH, min(1 - rect.origin.y, rect.size.height))

            DispatchQueue.main.async {
                cropRect = rect
                onCropDragged?(rect)
            }
            return
        }

        switch corner {
        case .body:
            rect.origin.x += dxNorm
            rect.origin.y += dyNorm
            
        case .topLeft:
            let newX = baseRect.origin.x + dxNorm
            let newY = baseRect.origin.y + dyNorm
            let newW = baseRect.size.width - dxNorm
            let newH = baseRect.size.height - dyNorm
            
            if newW >= minSizeW && newH >= minSizeH {
                rect.origin.x = newX
                rect.origin.y = newY
                rect.size.width = newW
                rect.size.height = newH
            }
            
        case .topRight:
            let newY = baseRect.origin.y + dyNorm
            let newW = baseRect.size.width + dxNorm
            let newH = baseRect.size.height - dyNorm
            
            if newW >= minSizeW && newH >= minSizeH {
                rect.origin.y = newY
                rect.size.width = newW
                rect.size.height = newH
            }
            
        case .bottomLeft:
            let newX = baseRect.origin.x + dxNorm
            let newW = baseRect.size.width - dxNorm
            let newH = baseRect.size.height + dyNorm
            
            if newW >= minSizeW && newH >= minSizeH {
                rect.origin.x = newX
                rect.size.width = newW
                rect.size.height = newH
            }
            
        case .bottomRight:
            let newW = baseRect.size.width + dxNorm
            let newH = baseRect.size.height + dyNorm
            
            if newW >= minSizeW && newH >= minSizeH {
                rect.size.width = newW
                rect.size.height = newH
            }
        }

        rect.origin.x = max(0, min(1 - rect.size.width, rect.origin.x))
        rect.origin.y = max(0, min(1 - rect.size.height, rect.origin.y))
        rect.size.width = max(minSizeW, min(1 - rect.origin.x, rect.size.width))
        rect.size.height = max(minSizeH, min(1 - rect.origin.y, rect.size.height))

        DispatchQueue.main.async {
            cropRect = rect
            onCropDragged?(rect)
        }
    }

    private func resizeWithLockedAspectRatio(
        corner: Corner,
        dxNorm: CGFloat,
        dyNorm: CGFloat,
        baseRect: CGRect,
        minSizeW: CGFloat,
        minSizeH: CGFloat,
        aspectRatio: CGFloat
    ) -> CGRect {
        let anchor: CGPoint
        let baseCorner: CGPoint
        let direction: CGPoint

        switch corner {
        case .topLeft:
            anchor = CGPoint(x: baseRect.maxX, y: baseRect.maxY)
            baseCorner = CGPoint(x: baseRect.minX, y: baseRect.minY)
            direction = CGPoint(x: -1, y: -1)
        case .topRight:
            anchor = CGPoint(x: baseRect.minX, y: baseRect.maxY)
            baseCorner = CGPoint(x: baseRect.maxX, y: baseRect.minY)
            direction = CGPoint(x: 1, y: -1)
        case .bottomLeft:
            anchor = CGPoint(x: baseRect.maxX, y: baseRect.minY)
            baseCorner = CGPoint(x: baseRect.minX, y: baseRect.maxY)
            direction = CGPoint(x: -1, y: 1)
        case .bottomRight:
            anchor = CGPoint(x: baseRect.minX, y: baseRect.minY)
            baseCorner = CGPoint(x: baseRect.maxX, y: baseRect.maxY)
            direction = CGPoint(x: 1, y: 1)
        case .body:
            return baseRect
        }

        let proposedCorner = CGPoint(
            x: baseCorner.x + dxNorm,
            y: baseCorner.y + dyNorm
        )
        let widthDelta = abs(proposedCorner.x - anchor.x)
        let heightDelta = abs(proposedCorner.y - anchor.y)

        let minWidth = max(minSizeW, minSizeH * aspectRatio)
        var width = max(widthDelta, heightDelta * aspectRatio, minWidth)
        var height = width / aspectRatio

        let maxWidthByX: CGFloat
        let maxHeightByY: CGFloat
        switch corner {
        case .topLeft:
            maxWidthByX = anchor.x
            maxHeightByY = anchor.y
        case .topRight:
            maxWidthByX = 1 - anchor.x
            maxHeightByY = anchor.y
        case .bottomLeft:
            maxWidthByX = anchor.x
            maxHeightByY = 1 - anchor.y
        case .bottomRight:
            maxWidthByX = 1 - anchor.x
            maxHeightByY = 1 - anchor.y
        case .body:
            maxWidthByX = width
            maxHeightByY = height
        }

        let maxWidthByY = maxHeightByY * aspectRatio
        let maxWidth = max(0.0001, min(maxWidthByX, maxWidthByY))
        width = min(width, maxWidth)
        if maxWidth < minWidth {
            width = maxWidth
        }
        height = width / aspectRatio

        let originX = direction.x < 0 ? anchor.x - width : anchor.x
        let originY = direction.y < 0 ? anchor.y - height : anchor.y

        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    private func trackerPivotDragGesture(videoFrame: CGRect, trackerPixelRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard showTrackerTarget else { return }
                guard NSEvent.modifierFlags.contains(.command) else {
                    isDraggingTrackerPivot = false
                    return
                }

                if !isDraggingTrackerPivot {
                    let hitArea = trackerPixelRect.insetBy(dx: -6, dy: -6)
                    guard hitArea.contains(value.startLocation) else { return }
                    isDraggingTrackerPivot = true
                    trackerPivotStart = trackerPivot
                    updatePivotCursor()
                }

                let cropWidthPixels = max(0.0001, cropRect.width * videoFrame.width)
                let cropHeightPixels = max(0.0001, cropRect.height * videoFrame.height)
                let deltaPivotX = value.translation.width / cropWidthPixels
                let deltaPivotY = value.translation.height / cropHeightPixels
                let nextPivot = CGPoint(
                    x: trackerPivotStart.x + deltaPivotX,
                    y: trackerPivotStart.y + deltaPivotY
                )
                trackerPivot = CropTrackerTarget.clampUnitPoint(nextPivot)
            }
            .onEnded { _ in
                isDraggingTrackerPivot = false
                trackerPivotStart = trackerPivot
                updatePivotCursor()
            }
    }

    private func trackerPinchGesture() -> some Gesture {
        MagnificationGesture()
            .onChanged { magnification in
                guard showTrackerTarget else { return }
                let base = pinchBaseScale ?? trackerScale
                if pinchBaseScale == nil {
                    pinchBaseScale = base
                }
                let newScale = base * magnification
                trackerScale = max(CropTrackerTarget.minScale, min(CropTrackerTarget.maxScale, newScale))
            }
            .onEnded { _ in
                pinchBaseScale = nil
            }
    }

    private func installCommandKeyMonitor() {
        guard commandKeyMonitor == nil else { return }
        commandKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            isCommandPressed = event.modifierFlags.contains(.command)
            updatePivotCursor()
            return event
        }
    }

    private func removeCommandKeyMonitor() {
        if let monitor = commandKeyMonitor {
            NSEvent.removeMonitor(monitor)
            commandKeyMonitor = nil
        }
    }

    private func hidePivotCursorIfNeeded() {
        guard isPivotCursorVisible else { return }
        NSCursor.pop()
        isPivotCursorVisible = false
    }

    private func updatePivotCursor() {
        let isHoveringTracker: Bool = {
            guard let hoverLocation else { return false }
            let hitArea = lastTrackerPixelRect.insetBy(dx: -6, dy: -6)
            return hitArea.contains(hoverLocation)
        }()
        let shouldShowPivotCursor = showTrackerTarget && isCommandPressed && isHoveringTracker

        if shouldShowPivotCursor {
            guard !isPivotCursorVisible else { return }
            NSCursor.openHand.push()
            isPivotCursorVisible = true
            return
        }

        hidePivotCursorIfNeeded()
    }
}
