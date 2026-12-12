import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum StagingImageFormat: String, CaseIterable, Identifiable {
    case jpeg80
    case heic80
    case png

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jpeg80: return "压缩为 JPG (80%)"
        case .heic80: return "转为 HEIC (高压缩)"
        case .png: return "转为 PNG"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg80: return "jpg"
        case .heic80: return "heic"
        case .png: return "png"
        }
    }

    var utType: UTType {
        switch self {
        case .jpeg80: return .jpeg
        case .heic80: return .heic
        case .png: return .png
        }
    }

    var quality: Double? {
        switch self {
        case .jpeg80, .heic80: return 0.8
        case .png: return nil
        }
    }
}

/// 暂存架顺手处理纯逻辑（非 MainActor，适合后台线程调用与单测）
enum StagingProcessor {
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "bmp", "gif",
    ]

    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    static func fileSize(_ url: URL) -> UInt64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.uint64Value
    }

    /// 用 macOS 原生 ditto 打包一个或多个文件/文件夹为标准 ZIP（保留中文名、目录结构与元数据）
    static func createZip(from urls: [URL], into outputDir: URL) throws -> URL {
        let validURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !validURLs.isEmpty else {
            throw NSError(domain: "MacTool.Staging", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有可打包的有效文件"])
        }

        let fm = FileManager.default
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let baseName: String
        if validURLs.count == 1 {
            baseName = validURLs[0].deletingPathExtension().lastPathComponent
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            baseName = "暂存打包-\(formatter.string(from: Date()))"
        }
        let zipURL = CaptureFiles.uniqueURL(in: outputDir, fileName: "\(baseName).zip")

        // 构造临时根目录，把待打包项收集进去，避免把源文件的上层绝对路径带进 ZIP
        let workDir = fm.temporaryDirectory.appendingPathComponent("MacToolZip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        for source in validURLs {
            let dest = CaptureFiles.uniqueURL(in: workDir, fileName: source.lastPathComponent)
            try fm.copyItem(at: source, to: dest)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", workDir.path, zipURL.path]
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        try process.run()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0, fm.fileExists(atPath: zipURL.path) else {
            let detail = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "打包失败"
            throw NSError(domain: "MacTool.Staging", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: detail])
        }
        return zipURL
    }

    /// 用原生 ImageIO 压缩/转换图片，可选按最长边缩放
    static func convertImage(
        at source: URL,
        format: StagingImageFormat,
        maxPixelDimension: Int? = nil,
        into outputDir: URL
    ) throws -> (url: URL, originalBytes: UInt64, outputBytes: UInt64) {
        let originalBytes = fileSize(source)
        guard let imgSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            throw NSError(domain: "MacTool.Staging", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法读取图片文件"])
        }

        let cgImage: CGImage
        if let maxDim = maxPixelDimension, maxDim > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(imgSource, 0, options as CFDictionary) else {
                throw NSError(domain: "MacTool.Staging", code: 3, userInfo: [NSLocalizedDescriptionKey: "图片缩放失败"])
            }
            cgImage = thumb
        } else {
            guard let full = CGImageSourceCreateImageAtIndex(imgSource, 0, nil) else {
                throw NSError(domain: "MacTool.Staging", code: 3, userInfo: [NSLocalizedDescriptionKey: "图片解码失败"])
            }
            cgImage = full
        }

        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let stem = source.deletingPathExtension().lastPathComponent
        let targetName = "\(stem)-压缩.\(format.fileExtension)"
        let outURL = CaptureFiles.uniqueURL(in: outputDir, fileName: targetName)

        guard let destination = CGImageDestinationCreateWithURL(outURL as CFURL, format.utType.identifier as CFString, 1, nil) else {
            throw NSError(domain: "MacTool.Staging", code: 4, userInfo: [NSLocalizedDescriptionKey: "当前系统不支持导出 \(format.fileExtension.uppercased())"])
        }

        var props: [CFString: Any] = [:]
        if let quality = format.quality {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "MacTool.Staging", code: 5, userInfo: [NSLocalizedDescriptionKey: "图片写入失败"])
        }

        return (outURL, originalBytes, fileSize(outURL))
    }
}
