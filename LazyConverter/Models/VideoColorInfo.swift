//
//  VideoColorInfo.swift
//  LazyConverter
//
//  Created by Sebastián Agudelo on 20/01/26.
//


struct VideoColorInfo {
    let pixelFormat: String
    let colorPrimaries: String
    let colorTrc: String        // Transfer Characteristic
    let colorSpace: String      // YCbCr Matrix
    let colorRange: String      // tv/limited (16-235) o pc/full (0-255)
}

extension VideoColorInfo {
    private var isTenBit: Bool {
        pixelFormat.contains("10") || pixelFormat.hasPrefix("p010")
    }

    var isHDR: Bool {
        colorTrc == "smpte2084" || colorTrc == "arib-std-b67"
    }

    func ffmpegScaleColorMatrix() -> String {
        switch colorSpace {
        case "bt470bg", "smpte170m", "bt601": return "smpte170m"
        case "bt2020nc", "bt2020ncl", "bt2020", "bt2020c", "bt2020cl": return "bt2020"
        case "smpte240m": return "smpte240m"
        default: return "bt709"
        }
    }

    func superCompressionHEVCPixelFormat() -> String {
        isTenBit ? "p010le" : "yuv420p"
    }

    func superCompressionHEVCProfile() -> String {
        isTenBit ? "main10" : "main"
    }

    func validFFmpegPixelFormat() -> String {
        switch pixelFormat {
        case "yuv420p10le":
            return "yuv420p"
        default:
            return pixelFormat
        }
    }

    func validFFmpegPrimaries() -> String {
        switch colorPrimaries {
        case "bt709": return "bt709"
        case "bt2020", "bt2020nc", "bt2020ncl", "bt2020c": return "bt2020"
        case "smpte170m", "bt470bg": return "smpte170m"
        case "smpte240m": return "smpte240m"
        default: return "bt709"
        }
    }
    
    func validFFmpegTrc() -> String {
        switch colorTrc {
        case "bt709": return "bt709"
        case "iec61966-2-1": return "iec61966-2-1"
        case "gamma22": return "gamma22"
        case "gamma28": return "gamma28"
        case "smpte170m": return "smpte170m"
        case "smpte2084": return "smpte2084"  // PQ
        case "arib-std-b67": return "arib-std-b67"  // HLG
        default: return "bt709"
        }
    }
    
    func validFFmpegColorspace() -> String {
        switch colorSpace {
        case "bt709": return "bt709"
        case "bt470bg", "smpte170m", "bt601": return "smpte170m"
        case "bt2020nc", "bt2020ncl", "bt2020": return "bt2020nc"
        case "bt2020c", "bt2020cl": return "bt2020c"
        case "smpte240m": return "smpte240m"
        default: return "bt709"
        }
    }
    
    func validFFmpegRange() -> String {
        return colorRange == "pc" ? "pc" : "tv"
    }

    func ffmpegOutputColorArguments(videoCodec: String? = nil) -> [String] {
        var arguments = [
            "-color_primaries", validFFmpegPrimaries(),
            "-color_trc", validFFmpegTrc(),
            "-colorspace", validFFmpegColorspace(),
            "-color_range", validFFmpegRange(),
        ]
        if videoCodec == "libx265" {
            let x265Range = validFFmpegRange() == "pc" ? "full" : "limited"
            arguments += [
                "-x265-params",
                "colorprim=\(validFFmpegPrimaries()):transfer=\(validFFmpegTrc()):colormatrix=\(validFFmpegColorspace()):range=\(x265Range)",
            ]
        }
        if videoCodec == "h264_videotoolbox" || videoCodec == "libx264" {
            arguments += ["-bsf:v", h264MetadataBitstreamFilter()]
        }
        return arguments
    }

    private func h264MetadataBitstreamFilter() -> String {
        let primaries = ["bt709": 1, "smpte170m": 6, "smpte240m": 7, "bt2020": 9][validFFmpegPrimaries()] ?? 1
        let transfer = ["bt709": 1, "gamma22": 4, "gamma28": 5, "smpte170m": 6, "smpte240m": 7, "iec61966-2-1": 13, "smpte2084": 16, "arib-std-b67": 18][validFFmpegTrc()] ?? 1
        let matrix = ["bt709": 1, "smpte170m": 6, "smpte240m": 7, "bt2020nc": 9, "bt2020c": 10][validFFmpegColorspace()] ?? 1
        let range = validFFmpegRange() == "pc" ? 1 : 0
        return "h264_metadata=colour_primaries=\(primaries):transfer_characteristics=\(transfer):matrix_coefficients=\(matrix):video_full_range_flag=\(range)"
    }
}
