import CoreGraphics
import Foundation
import ImageIO
import Vision
import YapCore

// Reads the text in a photo with Apple Vision, on this device.
//
// This is its own target, not part of YapCore, on purpose: whatever YapCore imports is linked
// into Yap Keyboard and the Live Activity extension as well, and Vision brings Core ML with
// it. Only the Yap app links YapVision.

public enum YapVisualTextRecognizer {
    /// Every line Vision finds, with where it is. Accurate recognition with language
    /// correction: a whiteboard is handwriting, and that is what the slower path is for.
    ///
    /// Synchronous, and takes a few hundred milliseconds. Call it off the main thread.
    public static func recognizeLines(
        in image: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> [YapRecognizedTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let box = observation.boundingBox
            return YapRecognizedTextLine(
                text: text,
                confidence: Double(best.confidence),
                minX: Double(box.minX),
                midY: Double(box.midY),
                height: Double(box.height)
            )
        }
    }

    /// The photo's text in reading order, or `nil` when there is none or Vision failed.
    public static func recognizeText(in image: CGImage) -> String? {
        guard let lines = try? recognizeLines(in: image) else { return nil }
        return YapVisualOCRText.assemble(lines)
    }

    /// As above, from a stored photo. The photo is already upright.
    public static func recognizeText(jpegData: Data) -> String? {
        YapVisualImageProcessor.decode(jpegData).flatMap(recognizeText(in:))
    }
}
