//
//  CropDynamicKeyframe.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 10/02/26.
//

import Foundation
import CoreGraphics

struct CropDynamicKeyframe: Codable, Equatable {
    let time: Double
    let crop: String
}

struct DynamicCropExpressions {
    let clipDuration: Double
    let firstCrop: (x: Double, y: Double, w: Double, h: Double)
    let hasVariableSize: Bool
    let xExpr: String
    let yExpr: String
    let wExpr: String?
    let hExpr: String?
}

extension CropDynamicKeyframe {
    static func buildDynamicCropFilter(
        keyframes: [CropDynamicKeyframe],
        sourceDuration: Double,
        trimStart: Double?,
        trimEnd: Double?,
        setptsFilter: String
    ) -> String? {
        guard let exprs = buildEasingExpressions(
            keyframes: keyframes,
            sourceDuration: sourceDuration,
            trimStart: trimStart,
            trimEnd: trimEnd,
            timeVariable: "t"
        ) else {
            return nil
        }

        let firstCrop = exprs.firstCrop
        if !exprs.hasVariableSize {
            return
                "trim=0:\(dot(exprs.clipDuration, decimals: 3)),crop='x=\(exprs.xExpr):y=\(exprs.yExpr):w=\(dot(firstCrop.w)):h=\(dot(firstCrop.h)):exact=1',settb=1/9000,\(setptsFilter)"
        }

        guard let cropWExpr = exprs.wExpr, let cropHExpr = exprs.hExpr else { return nil }

        // Zoom dinámico manteniendo salida estable:
        // escalamos según el tamaño interpolado del crop y luego recortamos al tamaño base.
        let zoomExpr =
            "min(\(dot(firstCrop.w))/max(\(cropWExpr),1),\(dot(firstCrop.h))/max(\(cropHExpr),1))"
        let scaledXExpr = "(\(exprs.xExpr))*\(zoomExpr)"
        let scaledYExpr = "(\(exprs.yExpr))*\(zoomExpr)"

        return
            "trim=0:\(dot(exprs.clipDuration, decimals: 3)),scale=w='iw*\(zoomExpr)':h='ih*\(zoomExpr)':eval=frame,crop='x=\(scaledXExpr):y=\(scaledYExpr):w=\(dot(firstCrop.w)):h=\(dot(firstCrop.h)):exact=1',settb=1/9000,\(setptsFilter)"
    }

    static func buildEasingExpressions(
        keyframes: [CropDynamicKeyframe],
        sourceDuration: Double,
        trimStart: Double?,
        trimEnd: Double?,
        timeVariable: String = "t"
    ) -> DynamicCropExpressions? {
        let clipStart = resolvedClipStart(trimStart: trimStart, sourceDuration: sourceDuration)
        let clipEnd = resolvedClipEnd(
            trimEnd: trimEnd, sourceDuration: sourceDuration, start: clipStart)
        guard clipEnd > clipStart else { return nil }
        let clipDuration = max(0.0, clipEnd - clipStart)
        guard clipDuration > 0 else { return nil }

        let epsilon = 0.000001
        let sorted = keyframes
            .filter { point in point.time >= (clipStart - epsilon) && point.time <= (clipEnd + epsilon) }
            .sorted { lhs, rhs in lhs.time < rhs.time }
        guard !sorted.isEmpty else { return nil }

        let parsedPoints = sorted.compactMap {
            keyframe -> (time: Double, crop: (x: Double, y: Double, w: Double, h: Double))? in
            guard let parsed = parseCrop(keyframe.crop) else { return nil }
            return (time: keyframe.time, crop: parsed)
        }
        guard parsedPoints.count == sorted.count else { return nil }

        let firstTime = parsedPoints[0].time
        let firstCrop = parsedPoints[0].crop
        if sorted.count == 1 {
            return DynamicCropExpressions(
                clipDuration: clipDuration,
                firstCrop: firstCrop,
                hasVariableSize: false,
                xExpr: dot(firstCrop.x),
                yExpr: dot(firstCrop.y),
                wExpr: dot(firstCrop.w),
                hExpr: dot(firstCrop.h)
            )
        }

        let hasVariableSize = parsedPoints.contains {
            abs($0.crop.w - firstCrop.w) > 0.5 || abs($0.crop.h - firstCrop.h) > 0.5
        }

        let nSects = sorted.count - 1
        let easeType = sorted.count > 4 ? "linear" : "easeInOutSine"
        var cropXExprParts: [String] = []
        var cropYExprParts: [String] = []
        var cropWExprParts: [String] = []
        var cropHExprParts: [String] = []
        for sect in 0..<nSects {
            let leftCrop = parsedPoints[sect].crop
            let rightCrop = parsedPoints[sect + 1].crop

            let startTime = parsedPoints[sect].time - firstTime
            var endTime = parsedPoints[sect + 1].time - firstTime
            if sect + 2 > nSects {
                endTime = clipDuration
            }

            let sectDuration = endTime - startTime
            if sectDuration <= 0.0000001 { continue }

            let startTimeStr = dot(startTime, decimals: 3)
            let endTimeStr = dot(endTime, decimals: 3)
            let sectDurationStr = dot(sectDuration, decimals: 3)
            let easeP = "((\(timeVariable)-\(startTimeStr))/\(sectDurationStr))"

            guard
                let easeX = getEasingExpression(
                    easingFunc: easeType,
                    easeA: "(\(dot(leftCrop.x)))",
                    easeB: "(\(dot(rightCrop.x)))",
                    easeP: easeP
                ),
                let easeY = getEasingExpression(
                    easingFunc: easeType,
                    easeA: "(\(dot(leftCrop.y)))",
                    easeB: "(\(dot(rightCrop.y)))",
                    easeP: easeP
                )
            else {
                continue
            }

            let easeW: String?
            let easeH: String?
            if hasVariableSize {
                easeW = getEasingExpression(
                    easingFunc: easeType,
                    easeA: "(\(dot(leftCrop.w)))",
                    easeB: "(\(dot(rightCrop.w)))",
                    easeP: easeP
                )
                easeH = getEasingExpression(
                    easingFunc: easeType,
                    easeA: "(\(dot(leftCrop.h)))",
                    easeB: "(\(dot(rightCrop.h)))",
                    easeP: easeP
                )
                if easeW == nil || easeH == nil { continue }
            } else {
                easeW = nil
                easeH = nil
            }

            if sect == nSects - 1 {
                cropXExprParts.append("between(\(timeVariable),\(startTimeStr),\(endTimeStr))*\(easeX)")
                cropYExprParts.append("between(\(timeVariable),\(startTimeStr),\(endTimeStr))*\(easeY)")
                if let easeW, let easeH {
                    cropWExprParts.append("between(\(timeVariable),\(startTimeStr),\(endTimeStr))*\(easeW)")
                    cropHExprParts.append("between(\(timeVariable),\(startTimeStr),\(endTimeStr))*\(easeH)")
                }
            } else {
                cropXExprParts.append("(gte(\(timeVariable),\(startTimeStr))*lt(\(timeVariable),\(endTimeStr)))*\(easeX)")
                cropYExprParts.append("(gte(\(timeVariable),\(startTimeStr))*lt(\(timeVariable),\(endTimeStr)))*\(easeY)")
                if let easeW, let easeH {
                    cropWExprParts.append("(gte(\(timeVariable),\(startTimeStr))*lt(\(timeVariable),\(endTimeStr)))*\(easeW)")
                    cropHExprParts.append("(gte(\(timeVariable),\(startTimeStr))*lt(\(timeVariable),\(endTimeStr)))*\(easeH)")
                }
            }
        }

        guard !cropXExprParts.isEmpty, !cropYExprParts.isEmpty else { return nil }
        if hasVariableSize && (cropWExprParts.isEmpty || cropHExprParts.isEmpty) { return nil }

        return DynamicCropExpressions(
            clipDuration: clipDuration,
            firstCrop: firstCrop,
            hasVariableSize: hasVariableSize,
            xExpr: cropXExprParts.joined(separator: "+"),
            yExpr: cropYExprParts.joined(separator: "+"),
            wExpr: hasVariableSize ? cropWExprParts.joined(separator: "+") : dot(firstCrop.w),
            hExpr: hasVariableSize ? cropHExprParts.joined(separator: "+") : dot(firstCrop.h)
        )
    }

    /// Interpolates a normalized (0...1, top-left origin) rect from `keyframes` at `time`,
    /// matching the easing strategy used by `buildEasingExpressions`.
    static func interpolateNormalizedRect(
        from keyframes: [CropDynamicKeyframe],
        at time: Double,
        videoSize: CGSize
    ) -> CGRect? {
        let sorted = keyframes.sorted { $0.time < $1.time }
        guard !sorted.isEmpty,
              abs(videoSize.width) > 0,
              abs(videoSize.height) > 0 else { return nil }

        let totalW = Double(max(1, abs(videoSize.width)))
        let totalH = Double(max(1, abs(videoSize.height)))

        if sorted.count == 1 {
            guard let a = parseCrop(sorted[0].crop) else { return nil }
            return clampNormalizedRect(CGRect(
                x: a.x / totalW,
                y: a.y / totalH,
                width: a.w / totalW,
                height: a.h / totalH
            ))
        }

        var before = sorted[0]
        var after = sorted[sorted.count - 1]
        for kf in sorted where kf.time <= time {
            before = kf
        }
        for kf in sorted.reversed() where kf.time >= time {
            after = kf
        }

        guard let a = parseCrop(before.crop), let b = parseCrop(after.crop) else { return nil }

        let t: Double
        if before.time >= after.time {
            t = 0
        } else {
            t = min(max((time - before.time) / (after.time - before.time), 0), 1)
        }

        let ease = sorted.count > 4 ? t : 0.5 * (1.0 - cos(t * .pi))
        let px = a.x + (b.x - a.x) * ease
        let py = a.y + (b.y - a.y) * ease
        let pw = a.w + (b.w - a.w) * ease
        let ph = a.h + (b.h - a.h) * ease

        return clampNormalizedRect(CGRect(
            x: px / totalW,
            y: py / totalH,
            width: pw / totalW,
            height: ph / totalH
        ))
    }

    static func clampNormalizedRect(_ rect: CGRect) -> CGRect {
        var normalized = rect
        normalized.origin.x = max(0.0, min(1.0, normalized.origin.x))
        normalized.origin.y = max(0.0, min(1.0, normalized.origin.y))
        normalized.size.width = max(0.0001, min(1.0 - normalized.origin.x, normalized.size.width))
        normalized.size.height = max(0.0001, min(1.0 - normalized.origin.y, normalized.size.height))
        return normalized
    }

    private static func parseCrop(_ crop: String) -> (x: Double, y: Double, w: Double, h: Double)? {
        let parts = crop.split(separator: ":")
        guard parts.count == 4 else { return nil }

        guard
            let x = Double(parts[0]),
            let y = Double(parts[1]),
            let w = Double(parts[2]),
            let h = Double(parts[3])
        else {
            return nil
        }

        return (x, y, w, h)
    }
    
    private static func resolvedClipStart(trimStart: Double?, sourceDuration: Double) -> Double {
        if sourceDuration <= 0 {
            return max(0.0, trimStart ?? 0.0)
        }
        let rawStart = max(0.0, trimStart ?? 0.0)
        return min(rawStart, sourceDuration)
    }
    
    private static func resolvedClipEnd(trimEnd: Double?, sourceDuration: Double, start: Double) -> Double {
        let rawEnd: Double
        if let trimEnd {
            rawEnd = max(0.0, trimEnd)
        } else if sourceDuration > 0 {
            rawEnd = sourceDuration
        } else {
            rawEnd = start
        }
        
        if sourceDuration > 0 {
            return min(max(rawEnd, start), sourceDuration)
        }
        return max(rawEnd, start)
    }
    
    private static func getEasingExpression(
        easingFunc: String,
        easeA: String,
        easeB: String,
        easeP: String
    ) -> String? {
        if easeA == easeB {
            return easeA
        }
        let p = "(clip(\(easeP),0,1))"
        let t = "(2*\(p))"
        let m = "(\(p)-1)"
        
        if easingFunc == "instant" {
            return "if(lte(\(p),0),\(easeA),\(easeB))"
        }
        if easingFunc == "linear" {
            return "lerp(\(easeA), \(easeB), \(p))"
        }
        
        let ease: String
        if easingFunc == "easeInCubic" {
            ease = "\(p)^3"
        } else if easingFunc == "easeOutCubic" {
            ease = "1+\(m)^3"
        } else if easingFunc == "easeInOutCubic" {
            ease = "if(lt(\(t),1), \(p)*\(t)^2, 1+(\(m)^3)*4)"
        } else if easingFunc == "easeInOutSine" {
            ease = "0.5*(1-cos(\(p)*PI))"
        } else if easingFunc == "easeInCircle" {
            ease = "1-sqrt(1-\(p)^2)"
        } else if easingFunc == "easeOutCircle" {
            ease = "sqrt(1-\(m)^2)"
        } else if easingFunc == "easeInOutCircle" {
            ease = "if(lt(\(t),1), (1-sqrt(1-\(t)^2))*0.5, (sqrt(1-4*\(m)^2)+1)*0.5)"
        } else {
            return nil
        }
        
        return "(\(easeA)+(\(easeB)-\(easeA))*\(ease))"
    }
    
    private static func dot(_ value: Double, decimals: Int = 2) -> String {
        let factor = pow(10.0, Double(decimals))
        let rounded = (value * factor).rounded() / factor
        if rounded.truncatingRemainder(dividingBy: 1.0) == 0 {
            return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        }
        return String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }
}
