import Foundation

/// Pure on-device smart text transformations for the Clipboard Detail Pane
/// (JSON format/minify, strip newlines, URL encode/decode, Base64 encode/decode, extract links, uppercase/lowercase, Markdown quote).
public enum ClipboardTextTransformer {
    public enum Transform: String, CaseIterable, Identifiable, Sendable {
        case formatJSON = "JSON 格式化"
        case minifyJSON = "JSON 压缩"
        case stripNewlines = "去除换行"
        case urlEncode = "URL 编码"
        case urlDecode = "URL 解码"
        case base64Encode = "Base64 编码"
        case base64Decode = "Base64 解码"
        case extractLinks = "提取链接"
        case markdownQuote = "MD 引用"

        public var id: String { rawValue }
    }

    public static func apply(_ transform: Transform, to input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch transform {
        case .formatJSON:
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
                return nil
            }
            return String(data: pretty, encoding: .utf8)

        case .minifyJSON:
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let compact = try? JSONSerialization.data(withJSONObject: obj, options: []) else {
                return nil
            }
            return String(data: compact, encoding: .utf8)

        case .stripNewlines:
            return input
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty }
                .joined(separator: " ")

        case .urlEncode:
            return input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)

        case .urlDecode:
            return input.removingPercentEncoding

        case .base64Encode:
            return Data(input.utf8).base64EncodedString()

        case .base64Decode:
            guard let data = Data(base64Encoded: trimmed),
                  let decoded = String(data: data, encoding: .utf8) else {
                return nil
            }
            return decoded

        case .extractLinks:
            guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
                return nil
            }
            let ns = input as NSString
            let matches = detector.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
            let urls = matches.compactMap { $0.url?.absoluteString }
            return urls.isEmpty ? nil : urls.joined(separator: "\n")

        case .markdownQuote:
            return input
                .components(separatedBy: .newlines)
                .map { "> \($0)" }
                .joined(separator: "\n")
        }
    }
}
