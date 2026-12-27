import AppKit
import CoreText
import Foundation
import Vision

@main
struct CommunityPageOCRChecks {
    typealias OCR = CommunityPageOCR

    static func sample(_ text: String, width: Int = 1440, height: Int = 400, inverted: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if inverted {
            context.translateBy(x: CGFloat(width), y: CGFloat(height))
            context.rotate(by: .pi)
        }
        if !text.isEmpty {
            let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 84), .foregroundColor: NSColor.black])
            context.textPosition = CGPoint(x: 60, y: 160)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        return context.makeImage()!
    }

    static func mixedPage() -> CGImage {
        let context = CGContext(data: nil, width: 1440, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (index, text) in ["Read the next page", "今日はいい天気です", "欢迎阅读这本书"].enumerated() {
            context.draw(sample(text), in: CGRect(x: 0, y: (2 - index) * 400, width: 1440, height: 400))
        }
        return context.makeImage()!
    }

    static func main() async throws {
        let samples: [(OCR.Language, String)] = [(.english, "Read the next page"), (.japanese, "今日はいい天気です"),
                                                 (.simplified, "欢迎阅读这本书"), (.traditional, "歡迎閱讀這本書")]
        let supported = RecognizeTextRequest().supportedRecognitionLanguages
        let auto = try OCR.Language.automatic.languages(in: supported)
        print("Vision:", auto.map(\.maximalIdentifier))
        do { _ = try OCR.Language.japanese.languages(in: [.init(identifier: "en-US")]); fatalError("unsupported language") }
        catch OCR.Failure.unsupported {}
        for (language, expected) in samples {
            for choice in [language, .automatic] {
                let result = try await OCR.recognize(sample(expected), language: choice)
                print("\(choice.rawValue): \(expected) → \(result)")
                precondition(result.filter { !$0.isWhitespace } == expected.filter { !$0.isWhitespace }, "OCR mismatch: \(expected) → \(result)")
            }
        }
        let mixed = try await OCR.recognize(mixedPage(), language: .automatic)
        print("Mixed:", mixed)
        let compact = mixed.filter { !$0.isWhitespace }
        precondition(compact.contains("Readthenextpage") && compact.contains("天気です") && compact.contains("阅读这本书"), "Mixed: \(mixed)")
        let rotated = try await OCR.recognize(sample("Page number 25", inverted: true), orientation: .down, language: .english)
        precondition(rotated.contains("Page number 25"))
        let empty = try await OCR.recognize(sample(""), language: .automatic)
        precondition(empty.isEmpty)
        let large = sample("", width: 2400, height: 4800)
        let smaller = try OCR.prepared(large)
        precondition(smaller.width * smaller.height <= 8_000_000 && smaller.height <= 4096 && large.height == 4800)
        do { _ = try OCR.prepared(sample("", width: 16, height: 8192)); fatalError("invalid aspect ratio") }
        catch OCR.Failure.invalidImage {}
        let task = Task { try await OCR.recognize(large, language: .automatic) }
        task.cancel()
        do { _ = try await task.value; fatalError("cancelled result") } catch is CancellationError {}
        print("PASS: real Vision OCR, orientation, blank page, limits, unsupported language, cancellation")
    }
}
