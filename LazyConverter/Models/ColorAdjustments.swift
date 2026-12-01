//
//  ColorAdjustments.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 20/01/26.
//


import CoreGraphics
import CoreImage
import Foundation

struct ColorAdjustments: Codable, Equatable {
    var brightness: Double = 0.0    // -1.0 a 1.0
    var contrast: Double = 1.0      // 0.0 a 2.0 (UI range)
    var gamma: Double = 1.0         // 0.5 a 2.5
    var saturation: Double = 1.0    // 0.0 a 2.0
    var regionEnabled: Bool = false
    var regionRect: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    var regionDynamicEnabled: Bool = false
    var regionDynamicKeyframes: [CropDynamicKeyframe] = []
    
    static let `default` = ColorAdjustments()

    var hasColorChanges: Bool {
        brightness != 0.0 || contrast != 1.0 || gamma != 1.0 || saturation != 1.0
    }
    
    var isModified: Bool {
        hasColorChanges || regionEnabled
    }

    func needsPreviewRebuild(comparedTo other: ColorAdjustments) -> Bool {
        if brightness != other.brightness
            || contrast != other.contrast
            || gamma != other.gamma
            || saturation != other.saturation
            || regionEnabled != other.regionEnabled
            || regionDynamicEnabled != other.regionDynamicEnabled
            || regionDynamicKeyframes != other.regionDynamicKeyframes
        {
            return true
        }
        return !regionDynamicEnabled && regionRect != other.regionRect
    }
    
    func toFFmpegFilter(colorInfo: VideoColorInfo? = nil) -> String? {
        guard hasColorChanges else { return nil }
        
        var filters: [String] = []
        
        func fmt(_ value: Double) -> String {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        }

        if let colorInfo {
            let matrix = colorInfo.ffmpegScaleColorMatrix()
            let range = colorInfo.validFFmpegRange()
            filters.append("scale=in_color_matrix=\(matrix):in_range=\(range),format=rgb24")
        }
        
        // Match Core Image Rec.709 luma mix saturation
        if saturation != 1.0 {
            let s = saturation
            let lr = 0.2126
            let lg = 0.7152
            let lb = 0.0722
            
            let a = (1.0 - s) * lr
            let b = (1.0 - s) * lg
            let c = (1.0 - s) * lb
            
            filters.append(
                "colorchannelmixer=" +
                "rr=\(fmt(a + s)):rg=\(fmt(b)):rb=\(fmt(c)):" +
                "gr=\(fmt(a)):gg=\(fmt(b + s)):gb=\(fmt(c)):" +
                "br=\(fmt(a)):bg=\(fmt(b)):bb=\(fmt(c + s))"
            )
        }
        
        if brightness != 0.0 || contrast != 1.0 || gamma != 1.0 {
            let expr = "clip(pow(clip(((val/maxval-0.5)*\(fmt(contrast))+0.5+\(fmt(brightness))),0,1),\(fmt(gamma)))*maxval,0,maxval)"
            let escaped = expr.replacingOccurrences(of: ",", with: "\\,")
            filters.append("lutrgb=r='\(escaped)':g='\(escaped)':b='\(escaped)'")
        }

        if let colorInfo {
            let matrix = colorInfo.ffmpegScaleColorMatrix()
            let range = colorInfo.validFFmpegRange()
            filters.append("scale=out_color_matrix=\(matrix):out_range=\(range),format=\(colorInfo.validFFmpegPixelFormat())")
        }
        
        return filters.joined(separator: ",")
    }

    func toRegionalFFmpegFilterGraph(
        inputPad: String,
        outputPad: String,
        colorInfo: VideoColorInfo? = nil,
        sourceDuration: Double = 0,
        trimStart: Double? = nil,
        trimEnd: Double? = nil,
        videoSize: CGSize? = nil
    ) -> String? {
        guard regionEnabled, let colorFilter = toFFmpegFilter(colorInfo: colorInfo) else { return nil }

        func fmt(_ value: Double) -> String {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        }

        let overlayFmtSuffix = colorInfo == nil ? ":format=auto" : ":format=auto"

        if regionDynamicEnabled, !regionDynamicKeyframes.isEmpty,
           let size = videoSize, abs(size.width) > 1, abs(size.height) > 1
        {
            let srcW = Double(max(2, (Int(abs(size.width)) / 2) * 2))
            let srcH = Double(max(2, (Int(abs(size.height)) / 2) * 2))
            let srcWStr = fmt(srcW)
            let srcHStr = fmt(srcH)

            if let exprs = CropDynamicKeyframe.buildEasingExpressions(
                keyframes: regionDynamicKeyframes,
                sourceDuration: sourceDuration,
                trimStart: trimStart,
                trimEnd: trimEnd,
                timeVariable: "t"
            ), !exprs.hasVariableSize {
                let firstW = max(2, (Int(round(exprs.firstCrop.w)) / 2) * 2)
                let firstH = max(2, (Int(round(exprs.firstCrop.h)) / 2) * 2)
                let cropW = "max(2,trunc((\(firstW)*(iw/\(srcWStr)))/2)*2)"
                let cropH = "max(2,trunc((\(firstH)*(ih/\(srcHStr)))/2)*2)"
                let cropX = "trunc(((\(exprs.xExpr))*(iw/\(srcWStr)))/2)*2"
                let cropY = "trunc(((\(exprs.yExpr))*(ih/\(srcHStr)))/2)*2"
                let overX = "trunc(((\(exprs.xExpr))*(W/\(srcWStr)))/2)*2"
                let overY = "trunc(((\(exprs.yExpr))*(H/\(srcHStr)))/2)*2"

                return "\(inputPad)split=2[v_cbase][v_cregion];"
                    + "[v_cregion]crop=w='\(cropW)':h='\(cropH)':x='\(cropX)':y='\(cropY)':exact=1,\(colorFilter)[v_cgraded];"
                    + "[v_cbase][v_cgraded]overlay=x='\(overX)':y='\(overY)'\(overlayFmtSuffix):eval=frame\(outputPad)"
            }

            if let blendExprs = CropDynamicKeyframe.buildEasingExpressions(
                keyframes: regionDynamicKeyframes,
                sourceDuration: sourceDuration,
                trimStart: trimStart,
                trimEnd: trimEnd,
                timeVariable: "T"
            ), let wExpr = blendExprs.wExpr, let hExpr = blendExprs.hExpr {
                let normX = "((\(blendExprs.xExpr))/\(srcWStr))"
                let normY = "((\(blendExprs.yExpr))/\(srcHStr))"
                let normW = "((\(wExpr))/\(srcWStr))"
                let normH = "((\(hExpr))/\(srcHStr))"
                let blendFmt = colorInfo?.validFFmpegPixelFormat() ?? "rgb24"

                return "\(inputPad)split=2[v_cbase][v_cregion];"
                    + "[v_cbase]format=\(blendFmt)[v_cbase_fmt];"
                    + "[v_cregion]\(colorFilter),format=\(blendFmt)[v_cgraded];"
                    + "[v_cbase_fmt][v_cgraded]blend=all_expr='if(between(X/W,\(normX),\(normX)+\(normW))*between(Y/H,\(normY),\(normY)+\(normH)),B,A)'\(outputPad)"
            }
        }

        let rect = CropDynamicKeyframe.clampNormalizedRect(regionRect)
        let rx = fmt(rect.origin.x)
        let ry = fmt(rect.origin.y)
        let rw = fmt(rect.size.width)
        let rh = fmt(rect.size.height)

        let cropW = "max(2,trunc(iw*\(rw)/2)*2)"
        let cropH = "max(2,trunc(ih*\(rh)/2)*2)"
        let cropX = "trunc(iw*\(rx)/2)*2"
        let cropY = "trunc(ih*\(ry)/2)*2"
        let overX = "trunc(W*\(rx)/2)*2"
        let overY = "trunc(H*\(ry)/2)*2"

        return "\(inputPad)split=2[v_cbase][v_cregion];"
            + "[v_cregion]crop=w='\(cropW)':h='\(cropH)':x='\(cropX)':y='\(cropY)',\(colorFilter)[v_cgraded];"
            + "[v_cbase][v_cgraded]overlay=x='\(overX)':y='\(overY)'\(overlayFmtSuffix)\(outputPad)"
    }

    /// Applies the exact same non-linear RGB math as `toFFmpegFilter(colorInfo:)` for preview parity.
    func applying(to sourceImage: CIImage, atTime time: Double? = nil, colorInfo: VideoColorInfo? = nil) -> CIImage {
        guard hasColorChanges else { return sourceImage }

        let targetColorSpace = Self.nonLinearColorSpace(for: colorInfo)
        // Operate in non-linear gamma-encoded RGB so brightness, contrast, and gamma match FFmpeg's lutrgb.
        var image = sourceImage.matchedFromWorkingSpace(to: targetColorSpace) ?? sourceImage

        if saturation != 1.0 || contrast != 1.0 || brightness != 0.0 {
            let s = saturation
            let c = contrast
            let a = (1.0 - s) * 0.2126
            let b = (1.0 - s) * 0.7152
            let cCoeff = (1.0 - s) * 0.0722
            let bias = 0.5 * (1.0 - c) + brightness

            if let matrix = CIFilter(name: "CIColorMatrix") {
                matrix.setValue(image, forKey: kCIInputImageKey)
                matrix.setValue(CIVector(x: (a + s) * c, y: b * c, z: cCoeff * c, w: 0), forKey: "inputRVector")
                matrix.setValue(CIVector(x: a * c, y: (b + s) * c, z: cCoeff * c, w: 0), forKey: "inputGVector")
                matrix.setValue(CIVector(x: a * c, y: b * c, z: (cCoeff + s) * c, w: 0), forKey: "inputBVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
                matrix.setValue(CIVector(x: bias, y: bias, z: bias, w: 0), forKey: "inputBiasVector")
                if let output = matrix.outputImage {
                    image = output
                }
            }

            if let clamp = CIFilter(name: "CIColorClamp") {
                clamp.setValue(image, forKey: kCIInputImageKey)
                clamp.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputMinComponents")
                clamp.setValue(CIVector(x: 1, y: 1, z: 1, w: 1), forKey: "inputMaxComponents")
                if let output = clamp.outputImage {
                    image = output
                }
            }
        }

        if gamma != 1.0, let gammaAdjust = CIFilter(name: "CIGammaAdjust") {
            gammaAdjust.setValue(image, forKey: kCIInputImageKey)
            gammaAdjust.setValue(gamma, forKey: "inputPower")
            if let output = gammaAdjust.outputImage {
                image = output
            }
        }

        let graded = image.matchedToWorkingSpace(from: targetColorSpace) ?? image
        guard regionEnabled else { return graded }

        let extent = sourceImage.extent
        let resolvedRect: CGRect
        if regionDynamicEnabled, !regionDynamicKeyframes.isEmpty, let time,
           let interpolated = CropDynamicKeyframe.interpolateNormalizedRect(
               from: regionDynamicKeyframes,
               at: time,
               videoSize: extent.size
           )
        {
            resolvedRect = interpolated
        } else {
            resolvedRect = CropDynamicKeyframe.clampNormalizedRect(regionRect)
        }

        let ciX = extent.minX + resolvedRect.minX * extent.width
        let ciY = extent.minY + (1.0 - resolvedRect.maxY) * extent.height
        let ciRect = CGRect(
            x: ciX,
            y: ciY,
            width: resolvedRect.width * extent.width,
            height: resolvedRect.height * extent.height
        ).integral.intersection(extent)

        guard !ciRect.isEmpty else { return sourceImage }
        return graded.cropped(to: ciRect).composited(over: sourceImage)
    }

    private static func nonLinearColorSpace(for colorInfo: VideoColorInfo?) -> CGColorSpace {
        let name: CFString
        if colorInfo?.colorTrc == "iec61966-2-1" {
            name = CGColorSpace.sRGB
        } else if colorInfo?.validFFmpegPrimaries() == "bt2020", colorInfo?.isHDR == false {
            name = CGColorSpace.itur_2020
        } else {
            name = CGColorSpace.itur_709
        }
        return CGColorSpace(name: name) ?? CGColorSpaceCreateDeviceRGB()
    }
}
