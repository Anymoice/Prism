import CoreGraphics
import Foundation
import Vision

/// On-device Vision OCR + Regex sensitive information detector for 1-click screenshot redaction.
/// Detects phone numbers, emails, API keys/tokens (OpenAI/GitHub/Google/AWS/JWT), IPv4 addresses, and ID/card numbers.
public enum SensitiveInfoRedactor {
    public struct MatchBox: Sendable, Equatable {
        public let kind: String
        public let matchedText: String
        /// Normalized bounding box in top-left image coordinate space (`0...1`).
        public let normalizedTopLeftRect: CGRect

        public init(kind: String, matchedText: String, normalizedTopLeftRect: CGRect) {
            self.kind = kind
            self.matchedText = matchedText
            self.normalizedTopLeftRect = normalizedTopLeftRect
        }
    }

    public struct PatternRule: Sendable {
        public let kind: String
        public let regex: String
    }

    public static let rules: [PatternRule] = [
        PatternRule(kind: "Email", regex: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#),
        PatternRule(kind: "API Key", regex: #"(?:sk-[A-Za-z0-9_\-]{16,}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_\-]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[0-9A-Za-z\-]{10,})"#),
        PatternRule(kind: "JWT Token", regex: #"eyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#),
        PatternRule(kind: "Phone", regex: #"(?:\+?\d{1,3}[\-\s]?)?(?:1[3-9]\d{9}|\(?\d{3}\)?[\-\s]\d{3}[\-\s]\d{4})"#),
        PatternRule(kind: "IPv4", regex: #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#),
        PatternRule(kind: "ID/Card", regex: #"\b\d{15,19}[0-9Xx]?\b"#)
    ]

    /// Pure regex matcher (unit-testable without Vision).
    public static func detectSensitiveKinds(in text: String) -> [(kind: String, match: String)] {
        var found: [(String, String)] = []
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for rule in rules {
            guard let expr = try? NSRegularExpression(pattern: rule.regex, options: []) else { continue }
            for m in expr.matches(in: text, options: [], range: fullRange) {
                let sub = ns.substring(with: m.range)
                found.append((rule.kind, sub))
            }
        }
        return found
    }

    /// Runs local Vision OCR on `cgImage` and returns top-left normalized bounding boxes of sensitive strings.
    public static func detectSensitiveBoxes(in cgImage: CGImage) async -> [MatchBox] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["zh-Hans", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }

            guard let observations = request.results else { return [] }
            var boxes: [MatchBox] = []

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let str = candidate.string
                let ns = str as NSString
                let fullRange = NSRange(location: 0, length: ns.length)

                for rule in rules {
                    guard let expr = try? NSRegularExpression(pattern: rule.regex, options: []) else { continue }
                    let matches = expr.matches(in: str, options: [], range: fullRange)
                    for m in matches {
                        guard let swiftRange = Range(m.range, in: str) else { continue }
                        let matchedStr = String(str[swiftRange])
                        let rawBox: CGRect
                        if let subBox = try? candidate.boundingBox(for: swiftRange)?.boundingBox {
                            rawBox = subBox
                        } else {
                            rawBox = obs.boundingBox
                        }
                        // Convert Vision bottom-left normalized rect to top-left normalized rect with slight padding
                        let padX: CGFloat = 0.006
                        let padY: CGFloat = 0.008
                        let x = max(rawBox.origin.x - padX, 0)
                        let y = max((1.0 - rawBox.origin.y - rawBox.height) - padY, 0)
                        let w = min(rawBox.width + padX * 2, 1.0 - x)
                        let h = min(rawBox.height + padY * 2, 1.0 - y)
                        boxes.append(
                            MatchBox(
                                kind: rule.kind,
                                matchedText: matchedStr,
                                normalizedTopLeftRect: CGRect(x: x, y: y, width: w, height: h)
                            )
                        )
                    }
                }
            }
            return boxes
        }.value
    }
}
