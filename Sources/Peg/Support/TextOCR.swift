import CoreGraphics
import Foundation
import Vision

/// Offline text recognition using Apple's native Vision framework.
/// Zero third-party dependencies, no network calls, supports Chinese & English.
enum TextOCR {
    enum Failure: LocalizedError {
        case empty

        var errorDescription: String? {
            "没有识别到文字"
        }
    }

    static func recognize(_ image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try recognizeSync(image)
        }.value
    }

    private static func recognizeSync(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            throw Failure.empty
        }

        // Vision coordinates have origin at bottom-left (y goes up).
        // Group observations that sit on roughly the same visual line so
        // multi-column tables and aligned code read naturally left-to-right.
        struct Block {
            let text: String
            let box: CGRect
        }
        let blocks: [Block] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return Block(text: trimmed, box: obs.boundingBox)
        }
        guard !blocks.isEmpty else { throw Failure.empty }

        // Sort top-to-bottom first.
        let sorted = blocks.sorted { $0.box.midY > $1.box.midY }
        var lines: [[Block]] = []
        for block in sorted {
            if var lastLine = lines.last, let anchor = lastLine.first {
                let tolerance = max(anchor.box.height, block.box.height) * 0.5
                if abs(anchor.box.midY - block.box.midY) <= tolerance {
                    lastLine.append(block)
                    lines[lines.count - 1] = lastLine
                    continue
                }
            }
            lines.append([block])
        }

        let output = lines.map { line in
            line.sorted { $0.box.minX < $1.box.minX }
                .map(\.text)
                .joined(separator: "  ")
        }.joined(separator: "\n")

        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.empty }
        return trimmed
    }
}
