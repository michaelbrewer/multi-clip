import Foundation

public struct MaskResult: Equatable, Sendable {
    public let text: String
    public let didMask: Bool
    public let categories: [String]
}

public enum SensitiveDataMasker {
    private static let digit = "[0-9\u{FF10}-\u{FF19}]"
    private static let dbURLRegex = try! NSRegularExpression(
        pattern: #"\b(postgres(?:ql)?|mysql|mongodb(?:\+srv)?|rediss?)://([^:/@\s]+):([^@\s]+)@"#,
        options: [.caseInsensitive]
    )
    private static let labeledSecretRegex = try! NSRegularExpression(
        pattern: #"(?i)\b((?:aws_secret_access_key|secretaccesskey|aws_session_token|sessiontoken)["']?\s*[:=]\s*["']?)([A-Za-z0-9/+=_-]{20,})"#
    )
    private static let tokenRules: [(category: String, regex: NSRegularExpression, prefixLen: Int)] = [
        ("jwt", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}(?![A-Za-z0-9_-])"#), 3),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}(?![A-Za-z0-9_-])"#), 8),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])github_pat_[A-Za-z0-9_]{20,}(?![A-Za-z0-9_-])"#), 11),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}(?![A-Za-z0-9_-])"#), 4),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])sk-(?:proj-|ant-api\d*-)?[A-Za-z0-9_-]{20,}(?![A-Za-z0-9_-])"#), 3),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{16,}(?![A-Za-z0-9_-])"#), 5),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_-])"#), 4),
        ("api_key", try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}(?![A-Za-z0-9_-])"#), 4)
    ]
    private static let ssnRegex = try! NSRegularExpression(
        pattern: "(?<![0-9\u{FF10}-\u{FF19}A-Za-z_-])(\(digit){3})-(\(digit){2})-(\(digit){4})(?![0-9\u{FF10}-\u{FF19}A-Za-z_-])"
    )
    private static let cardCandidateRegex = try! NSRegularExpression(
        pattern: "(?<![0-9\u{FF10}-\u{FF19}A-Za-z_])(?:\(digit){4}[ -\u{FF0D}\u{3000}]\(digit){4}[ -\u{FF0D}\u{3000}]\(digit){4}[ -\u{FF0D}\u{3000}]\(digit){4,7}|\(digit){4}[ -\u{FF0D}\u{3000}]\(digit){6}[ -\u{FF0D}\u{3000}]\(digit){4,5}|\(digit){13,19})(?![0-9\u{FF10}-\u{FF19}A-Za-z_])"
    )

    public static func containsSensitiveData(_ input: String) -> Bool {
        mask(input).didMask
    }

    public static func mask(_ input: String) -> MaskResult {
        var text = input
        var categories: [String] = []

        func addCategory(_ cat: String) {
            if !categories.contains(cat) { categories.append(cat) }
        }

        // 1. PEM private keys (O(n) linear scan; never crosses another BEGIN header)
        let pemResult = redactPEMPrivateKeys(in: text)
        if pemResult.didMask {
            text = pemResult.text
            addCategory("private_key")
        }

        // 2. Database URLs with embedded passwords
        text = replaceMatches(in: text, regex: dbURLRegex) { match, nsText in
            let scheme = nsText.substring(with: match.range(at: 1))
            let user = nsText.substring(with: match.range(at: 2))
            addCategory("db_password")
            return "\(scheme)://\(user):••••••••@"
        }

        // 2b. Labeled AWS secret access keys & session tokens (.env, ~/.aws/credentials, JSON)
        text = replaceMatches(in: text, regex: labeledSecretRegex) { match, nsText in
            let prefix = nsText.substring(with: match.range(at: 1))
            let secret = nsText.substring(with: match.range(at: 2))
            addCategory("aws_secret")
            let suffix = String(secret.suffix(4))
            return "\(prefix)••••••••\(suffix)"
        }

        // 3. High-confidence API keys & JWTs
        for rule in tokenRules {
            text = replaceMatches(in: text, regex: rule.regex) { raw in
                addCategory(rule.category)
                let prefix = String(raw.prefix(rule.prefixLen))
                let suffix = String(raw.suffix(4))
                if rule.category == "jwt" {
                    return "\(prefix)••••.••••.••••\(suffix)"
                }
                return "\(prefix)••••••••\(suffix)"
            }
        }

        // 4. US Social Security Numbers (strict XXX-XX-XXXX + valid SSA area/group/serial)
        text = replaceMatches(in: text, regex: ssnRegex) { match, nsText in
            let area = nsText.substring(with: match.range(at: 1))
            let group = nsText.substring(with: match.range(at: 2))
            let serial = nsText.substring(with: match.range(at: 3))
            guard let areaInt = digitsToInt(area),
                  let groupInt = digitsToInt(group),
                  let serialInt = digitsToInt(serial),
                  areaInt != 0, areaInt != 666, areaInt < 900,
                  groupInt != 0, serialInt != 0 else {
                return nil
            }
            addCategory("ssn")
            return "•••-••-\(serial)"
        }

        // 5. Credit card numbers (13-19 digits, known IIN prefix, valid Luhn checksum)
        text = replaceMatches(in: text, regex: cardCandidateRegex) { raw in
            guard isValidCreditCard(raw) else { return nil }
            addCategory("credit_card")
            return maskDigitsPreservingFormat(raw, keepLast: 4)
        }

        return MaskResult(text: text, didMask: !categories.isEmpty, categories: categories)
    }

    private static func redactPEMPrivateKeys(in input: String) -> (text: String, didMask: Bool) {
        guard let firstBegin = input.range(of: "-----BEGIN "),
              let firstEnd = input.range(of: "-----END ", range: firstBegin.upperBound..<input.endIndex) else {
            return (input, false)
        }

        var result = ""
        var copyFrom = input.startIndex
        var pendingBeginStart: String.Index?
        var didMask = false
        var optionalBegin: Range<String.Index>? = firstBegin
        var optionalEnd: Range<String.Index>? = firstEnd

        while let e = optionalEnd {
            if let b = optionalBegin, b.lowerBound < e.lowerBound {
                if let headerEnd = parsePrivateKeyHeaderEnd(in: input, afterPrefix: b.upperBound) {
                    pendingBeginStart = b.lowerBound
                    optionalBegin = input.range(of: "-----BEGIN ", range: headerEnd..<input.endIndex)
                } else {
                    pendingBeginStart = nil
                    optionalBegin = input.range(of: "-----BEGIN ", range: b.upperBound..<input.endIndex)
                }
            } else {
                if let beginStart = pendingBeginStart,
                   let footerEnd = parsePrivateKeyHeaderEnd(in: input, afterPrefix: e.upperBound) {
                    if !didMask { result.reserveCapacity(input.count) }
                    result.append(contentsOf: input[copyFrom..<beginStart])
                    result.append("[REDACTED PRIVATE KEY]")
                    didMask = true
                    copyFrom = footerEnd
                    pendingBeginStart = nil
                    optionalEnd = input.range(of: "-----END ", range: footerEnd..<input.endIndex)
                    if let b = optionalBegin, b.lowerBound < footerEnd {
                        optionalBegin = input.range(of: "-----BEGIN ", range: footerEnd..<input.endIndex)
                    }
                } else {
                    optionalEnd = input.range(of: "-----END ", range: e.upperBound..<input.endIndex)
                    if pendingBeginStart == nil && optionalBegin == nil {
                        break
                    }
                }
            }
        }

        guard didMask else { return (input, false) }
        result.append(contentsOf: input[copyFrom..<input.endIndex])
        return (result, true)
    }

    private static func parsePrivateKeyHeaderEnd(in text: String, afterPrefix start: String.Index) -> String.Index? {
        var i = start
        var count = 0
        while i < text.endIndex && count < 64 {
            let ch = text[i]
            let isAllowed = (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9") || ch == " "
            guard isAllowed else { break }
            i = text.index(after: i)
            count += 1
        }
        guard text[start..<i].hasSuffix("PRIVATE KEY"),
              text[i...].hasPrefix("-----") else {
            return nil
        }
        return text.index(i, offsetBy: 5)
    }

    private static func digitsToInt(_ s: String) -> Int? {
        guard !s.isEmpty else { return nil }
        var value = 0
        for ch in s {
            guard let d = ch.wholeNumberValue else { return nil }
            value = value * 10 + d
        }
        return value
    }

    public static func isValidCreditCard(_ candidate: String) -> Bool {
        // Reject repeated separators like "--" or "  " that aren't formatted card numbers.
        if candidate.contains("--") || candidate.contains("  ") {
            return false
        }
        let digits = candidate.compactMap { $0.wholeNumberValue }
        guard digits.count >= 13 && digits.count <= 19 else { return false }
        guard matchesKnownCardIIN(digits) else { return false }
        return passesLuhn(digits)
    }

    public static func passesLuhn(_ digits: [Int]) -> Bool {
        guard digits.count >= 13 else { return false }
        var sum = 0
        let parity = digits.count % 2
        for (idx, digit) in digits.enumerated() {
            var v = digit
            if idx % 2 == parity {
                v *= 2
                if v > 9 { v -= 9 }
            }
            sum += v
        }
        return sum % 10 == 0
    }

    private static func matchesKnownCardIIN(_ digits: [Int]) -> Bool {
        let count = digits.count
        let d1 = digits[0]
        let d2 = digits[0] * 10 + digits[1]
        let d3 = d2 * 10 + digits[2]
        let d4 = d3 * 10 + digits[3]

        // Visa: 4... (13, 16, 19)
        if d1 == 4 && (count == 13 || count == 16 || count == 19) { return true }
        // Mastercard: 51-55 or 2221-2720 (16)
        if count == 16 && ((51...55).contains(d2) || (2221...2720).contains(d4)) { return true }
        // Amex: 34, 37 (15)
        if count == 15 && (d2 == 34 || d2 == 37) { return true }
        // Discover: 6011, 644-649, 65 (16, 19)
        if (count == 16 || count == 19) && (d4 == 6011 || (644...649).contains(d3) || d2 == 65) { return true }
        // Diners Club: 300-305, 36, 38, 39 (14, 16, 19)
        if (count == 14 || count == 16 || count == 19) && ((300...305).contains(d3) || d2 == 36 || d2 == 38 || d2 == 39) { return true }
        // JCB: 3528-3589 (16-19)
        if (16...19).contains(count) && (3528...3589).contains(d4) { return true }
        // UnionPay: 62 (16-19)
        if (16...19).contains(count) && d2 == 62 { return true }

        return false
    }

    private static func maskDigitsPreservingFormat(_ raw: String, keepLast: Int) -> String {
        let totalDigits = raw.filter { $0.wholeNumberValue != nil }.count
        let maskCount = max(0, totalDigits - keepLast)
        var seenDigits = 0
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            if ch.wholeNumberValue != nil {
                out.append(seenDigits < maskCount ? "•" : ch)
                seenDigits += 1
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (String) -> String?
    ) -> String {
        replaceMatches(in: text, regex: regex) { match, nsText in
            transform(nsText.substring(with: match.range))
        }
    }

    private static func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            if let replacement = transform(match, nsText) {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return mutable as String
    }
}
