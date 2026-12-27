import AppKit
import ExposureCore
import Vision

/// On-device OCR and QR detection (Vision).
enum TextRecognition {
    enum Outcome {
        case qr(String)
        case text(String)
        case nothing
    }

    static func recognize(_ image: CGImage, qos: DispatchQoS.QoSClass = .userInitiated) async -> Outcome {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: qos).async {
                let handler = VNImageRequestHandler(cgImage: image)
                let barcodes = VNDetectBarcodesRequest()
                barcodes.symbologies = [.qr]
                let text = VNRecognizeTextRequest()
                text.recognitionLevel = .accurate
                text.usesLanguageCorrection = true
                let supported = (try? text.supportedRecognitionLanguages()) ?? []
                let wanted = Locale.preferredLanguages + ["en-US", "de-DE", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR"]
                text.recognitionLanguages = wanted.filter { supported.contains($0) }.uniqued()
                try? handler.perform([barcodes, text])

                if let qr = barcodes.results?.compactMap(\.payloadStringValue).first {
                    cont.resume(returning: .qr(qr))
                    return
                }
                let w = CGFloat(image.width), h = CGFloat(image.height)
                let frags = (text.results ?? []).compactMap { o -> TextFragment? in
                    guard let s = o.topCandidates(1).first?.string else { return nil }
                    let b = o.boundingBox
                    return TextFragment(text: s, box: CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
                }
                let s = TextLayout.compose(frags)
                cont.resume(returning: s.isEmpty ? .nothing : .text(s))
            }
        }
    }

    /// Text boxes (image pixels, top-left origin) for "text only" pixelate/erase. Fast mode is enough here.
    static func textRects(_ image: CGImage, in region: IntRect) async -> [IntRect] {
        guard let crop = image.cropping(to: region.cgRect) else { return [] }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .fast
                try? VNImageRequestHandler(cgImage: crop).perform([req])
                let w = CGFloat(crop.width), h = CGFloat(crop.height)
                let rects = (req.results ?? []).map { o -> IntRect in
                    let b = o.boundingBox
                    let r = CGRect(x: CGFloat(region.x) + b.minX * w, y: CGFloat(region.y) + (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
                    return IntRect(r.insetBy(dx: -2, dy: -2))
                }
                cont.resume(returning: rects)
            }
        }
    }

    /// Runs OCR and puts the result on the clipboard, with a toast that offers the other line-break variant.
    @MainActor
    static func copyText(from image: CGImage) async {
        switch await recognize(image) {
        case let .qr(s):
            Output.copyString(s)
            Toast.show("QR code copied", detail: s)
        case let .text(raw):
            let joined = TextLayout.removeLineBreaks(raw)
            let first = Prefs.ocrRemoveBreaks ? joined : raw
            Output.copyString(first)
            let alt = Prefs.ocrRemoveBreaks ? "Keep line breaks" : "Remove line breaks"
            Toast.show("Text copied", detail: String(first.prefix(160)), action: (alt, {
                Output.copyString(Prefs.ocrRemoveBreaks ? raw : joined)
                Toast.show("Text copied", detail: nil)
            }))
        case .nothing:
            Toast.show("No text found", detail: nil)
        }
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
