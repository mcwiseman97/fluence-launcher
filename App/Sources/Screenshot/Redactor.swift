import AppKit
import Vision

/// Finds sensitive text in a picture on this Mac (nothing leaves it) and returns solid boxes to cover it:
/// email addresses, phone numbers, card numbers, API keys and tokens, private keys and long secret-looking strings.
enum Redactor {
    struct Finding {
        /// In the picture's point coordinates, origin at the bottom left.
        let rect: CGRect
        let kind: String
    }

    private static let patterns: [(kind: String, regex: NSRegularExpression)] = [
        ("email", #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#),
        ("key", #"\bsk-(?:ant-|proj-)?[A-Za-z0-9_\-]{16,}"#),
        ("key", #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}"#),
        ("key", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        ("key", #"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#),
        ("key", #"\bAIza[0-9A-Za-z_\-]{30,}"#),
        ("key", #"\b(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#),
        ("token", #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#),
        ("key", #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#),
        ("secret", #"(?i)(?:password|passwd|secret|token|api[_\- ]?key)\s*[:=]\s*\S{4,}"#),
        ("ssn", #"\b\d{3}-\d{2}-\d{4}\b"#),
        ("card", #"\b(?:\d[ \-]?){13,19}\b"#),
        // Long strings that mix letters and digits, the way generated secrets do.
        ("secret", #"\b(?=[A-Za-z0-9_\-+/=]*\d)(?=[A-Za-z0-9_\-+/=]*[A-Za-z])[A-Za-z0-9_\-+/=]{28,}\b"#),
    ].compactMap { kind, pattern in (try? NSRegularExpression(pattern: pattern)).map { (kind, $0) } }

    static func find(in image: CGImage, size: CGSize) async -> [Finding] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
            var findings: [Finding] = []
            let phones = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let text = candidate.string
                let whole = NSRange(text.startIndex..., in: text)
                var ranges: [(NSRange, String)] = []
                for (kind, regex) in patterns {
                    for match in regex.matches(in: text, range: whole) {
                        if kind == "card", !luhn(String(text[Range(match.range, in: text)!])) { continue }
                        ranges.append((match.range, kind))
                    }
                }
                for match in phones?.matches(in: text, range: whole) ?? [] { ranges.append((match.range, "phone")) }
                for (range, kind) in ranges {
                    guard let swiftRange = Range(range, in: text),
                          let box = try? candidate.boundingBox(for: swiftRange) else { continue }
                    let normalized = box.boundingBox
                    let rect = CGRect(x: normalized.minX * size.width, y: normalized.minY * size.height,
                                      width: normalized.width * size.width, height: normalized.height * size.height)
                    // A little extra all round, so letter edges don't peek out.
                    findings.append(Finding(rect: rect.insetBy(dx: -3, dy: -max(2, rect.height * 0.15)), kind: kind))
                }
            }
            return merge(findings)
        }.value
    }

    /// Overlapping finds (say, a key that also looks like a long secret) become one box.
    private static func merge(_ findings: [Finding]) -> [Finding] {
        var result: [Finding] = []
        for finding in findings {
            if let index = result.firstIndex(where: { $0.rect.intersects(finding.rect) }) {
                result[index] = Finding(rect: result[index].rect.union(finding.rect), kind: result[index].kind)
            } else {
                result.append(finding)
            }
        }
        return result
    }

    /// Card numbers pass the Luhn check; random long numbers mostly don't.
    private static func luhn(_ text: String) -> Bool {
        let digits = text.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (index, digit) in digits.reversed().enumerated() {
            if index % 2 == 1 { let doubled = digit * 2; sum += doubled > 9 ? doubled - 9 : doubled } else { sum += digit }
        }
        return sum % 10 == 0
    }
}
