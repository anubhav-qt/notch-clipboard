import CoreGraphics
import Vision

/// Reads visible text inside an image so search can match words in screenshots.
protocol ImageTextRecognizer: Sendable {
    func recognizeText(in image: CGImage) async -> String?
}

/// On-device Apple Vision text recognition. Runs off the main thread at utility priority.
struct VisionTextRecognizer: ImageTextRecognizer {
    func recognizeText(in image: CGImage) async -> String? {
        await Task.detached(priority: .utility) {
            Self.extractText(from: image)
        }.value
    }

    static func extractText(from image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }
        var lines: [String] = []
        for observation in observations {
            if let top = observation.topCandidates(1).first {
                let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }
        if lines.isEmpty {
            return nil
        }
        return lines.joined(separator: "\n")
    }
}
