import Foundation
import UIKit
import Vision

enum VisionOcrHelper {
    /// Scales an image down to a compact JPEG data URL (`maxLongEdge` = 1024px) for fast multimodal LLM calls.
    static func makeVisionJpegDataUrl(from imageData: Data, maxLongEdge: CGFloat = 1024, quality: CGFloat = 0.78) -> String? {
        guard let image = UIImage(data: imageData) else { return nil }
        let origSize = image.size
        guard origSize.width > 0 && origSize.height > 0 else { return nil }

        let longEdge = max(origSize.width, origSize.height)
        let targetSize: CGSize
        if longEdge > maxLongEdge {
            let scale = maxLongEdge / longEdge
            targetSize = CGSize(width: max(1, floor(origSize.width * scale)), height: max(1, floor(origSize.height * scale)))
        } else {
            targetSize = origSize
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let scaled = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        guard let jpegData = scaled.jpegData(compressionQuality: quality) else { return nil }
        return "data:image/jpeg;base64," + jpegData.base64EncodedString()
    }

    /// Runs Apple's on-device offline Chinese + English Vision OCR (`VNRecognizeTextRequest`).
    static func recognizeText(from imageData: Data) async -> String {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
            return ""
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    // Sort top-to-bottom (Vision origin is bottom-left, so higher minY comes first)
                    let sorted = observations.sorted { a, b in
                        let dy = abs(a.boundingBox.midY - b.boundingBox.midY)
                        if dy > 0.015 {
                            return a.boundingBox.midY > b.boundingBox.midY
                        }
                        return a.boundingBox.minX < b.boundingBox.minX
                    }
                    let lines = sorted.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }
}
