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

    /// Runs Apple's on-device offline Chinese + English Vision OCR (`VNRecognizeTextRequest`),
    /// and tags WeChat chat bubbles with `[我]` / `[对方]` using bubble green-color sampling + horizontal alignment
    /// so the LLM never confuses who sent which message (even with Vision image upload turned off).
    static func recognizeText(from imageData: Data) async -> String {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
            return ""
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let sampler = BubbleColorSampler(cgImage: cgImage)
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    // Sort top-to-bottom (Vision origin is bottom-left, so higher midY comes first)
                    let sorted = observations.sorted { a, b in
                        let dy = abs(a.boundingBox.midY - b.boundingBox.midY)
                        if dy > 0.015 {
                            return a.boundingBox.midY > b.boundingBox.midY
                        }
                        return a.boundingBox.minX < b.boundingBox.minX
                    }

                    var outputLines: [String] = []
                    var prevSpeaker: String? = nil
                    var prevMinY: CGFloat = 1.0

                    for obs in sorted {
                        guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                              !text.isEmpty else {
                            continue
                        }
                        let box = obs.boundingBox
                        // Keep top status/nav bar (WeChat contact title) and bottom input bar untagged
                        if box.maxY > 0.87 || box.minY < 0.10 {
                            outputLines.append(text)
                            prevSpeaker = nil
                            prevMinY = box.minY
                            continue
                        }

                        // Centered timestamp / system banner (e.g. "17:12", "4月30日 19:17")
                        let isCentered = abs(box.midX - 0.5) < 0.085 && box.width < 0.45
                        if isCentered && !(sampler?.isGreenBubble(box: box) ?? false) {
                            outputLines.append(text)
                            prevSpeaker = nil
                            prevMinY = box.minY
                            continue
                        }

                        var speaker: String? = nil
                        if let sampler = sampler, sampler.isGreenBubble(box: box) {
                            speaker = "[我]"
                        } else {
                            let leftGap = box.minX
                            let rightGap = 1.0 - box.maxX
                            // Continuation line inside the same multi-line bubble
                            let verticalGap = prevMinY - box.maxY
                            if let prev = prevSpeaker, verticalGap >= -0.01 && verticalGap < 0.025 {
                                speaker = prev
                            } else if leftGap > 0.24 && rightGap < leftGap - 0.04 {
                                speaker = "[我]"
                            } else if leftGap < 0.26 {
                                speaker = "[对方]"
                            }
                        }

                        if let tag = speaker {
                            outputLines.append("\(tag) \(text)")
                        } else {
                            outputLines.append(text)
                        }
                        prevSpeaker = speaker
                        prevMinY = box.minY
                    }

                    continuation.resume(returning: outputLines.joined(separator: "\n"))
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }
}

/// Lightweight downscaled sRGB pixel buffer (~500KB) for detecting WeChat green bubbles (both Light & Dark modes).
private final class BubbleColorSampler {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init?(cgImage: CGImage) {
        guard cgImage.width > 0 && cgImage.height > 0 else { return nil }
        let targetW = 240
        let targetH = max(1, Int(round(CGFloat(targetW) * CGFloat(cgImage.height) / CGFloat(cgImage.width))))
        var buffer = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let baseAddress = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: baseAddress,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: targetW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return true
        }
        guard drawn else { return nil }
        self.width = targetW
        self.height = targetH
        self.pixels = buffer
    }

    /// Samples border points immediately around a Vision normalized text box (origin bottom-left).
    /// Returns true if >= 2 border samples match WeChat's green bubble (Light #95EC69 or Dark #3EB575/#28B561).
    func isGreenBubble(box: CGRect) -> Bool {
        let padX: CGFloat = 0.014
        let padY: CGFloat = 0.008
        let pts: [(CGFloat, CGFloat)] = [
            (box.minX - padX, box.midY),
            (box.maxX + padX, box.midY),
            (box.minX, box.maxY + padY),
            (box.maxX, box.maxY + padY),
            (box.minX, box.minY - padY),
            (box.maxX, box.minY - padY),
        ]
        var greenHits = 0
        for (vx, vy) in pts {
            let px = min(max(Int(vx * CGFloat(width)), 0), width - 1)
            let py = min(max(Int((1.0 - vy) * CGFloat(height)), 0), height - 1)
            let offset = (py * width + px) * 4
            let r = Int(pixels[offset])
            let g = Int(pixels[offset + 1])
            let b = Int(pixels[offset + 2])
            if g >= 110 && (g - r) >= 20 && (g - b) >= 15 {
                greenHits += 1
            }
        }
        return greenHits >= 2
    }
}
