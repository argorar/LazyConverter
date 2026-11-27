//
//  ColorAdjustments.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 20/01/26.
//


import CoreImage
import Foundation

struct ColorAdjustments: Codable, Equatable {
    var brightness: Double = 0.0    // -1.0 a 1.0
    var contrast: Double = 1.0      // 0.0 a 2.0 (UI range)
    var gamma: Double = 1.0         // 0.5 a 2.5
    var saturation: Double = 1.0    // 0.0 a 2.0
    
    static let `default` = ColorAdjustments()
    
    var isModified: Bool {
        self != .default
    }
    
    func toFFmpegFilter(colorInfo: VideoColorInfo? = nil) -> String? {
        guard isModified else { return nil }
        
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
            filters.append("scale=out_color_matrix=\(matrix):out_range=\(range)")
        }
        
        return filters.joined(separator: ",")
    }

    /// Applies the exact same non-linear RGB math as `toFFmpegFilter(colorInfo:)` for preview parity.
    func applying(to sourceImage: CIImage, colorInfo: VideoColorInfo? = nil) -> CIImage {
        guard isModified else { return sourceImage }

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

        return image.matchedToWorkingSpace(from: targetColorSpace) ?? image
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
