//
//  SRTParser.swift
//  VideoSubtitle
//

import Foundation

enum SRTParserError: LocalizedError {
    case undecodableText

    var errorDescription: String? {
        switch self {
        case .undecodableText:
            String(localized: "無法辨識字幕檔的文字編碼。")
        }
    }
}

enum SRTParser {

    static func parse(fileURL: URL) throws -> [SubtitleCue] {
        let data = try Data(contentsOf: fileURL)
        guard let content = decode(data) else {
            throw SRTParserError.undecodableText
        }
        return parse(content)
    }

    static func parse(_ content: String) -> [SubtitleCue] {
        let normalized = content
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var cues: [SubtitleCue] = []

        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            guard let timeLineIndex = lines.firstIndex(where: { $0.contains("-->") }),
                  let (start, end) = parseTimeLine(lines[timeLineIndex]) else {
                continue
            }

            let text = cleanText(lines[(timeLineIndex + 1)...].joined(separator: "\n"))
            guard !text.isEmpty else { continue }

            cues.append(SubtitleCue(id: cues.count, start: start, end: end, text: text))
        }

        return cues.sorted { $0.start < $1.start }
    }

    // MARK: - 時間軸

    /// 解析 `00:01:02,345 --> 00:01:05,678` 這類時間行（毫秒分隔符也接受 `.`）。
    private static func parseTimeLine(_ line: String) -> (start: TimeInterval, end: TimeInterval)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let start = parseTimestamp(parts[0]),
              let end = parseTimestamp(parts[1]),
              end >= start else {
            return nil
        }
        return (start, end)
    }

    private static func parseTimestamp(_ raw: String) -> TimeInterval? {
        // 去掉座標等附加資訊（例如 "00:00:01,000 X1:0"），只留下時間本體。
        let token = raw.trimmingCharacters(in: .whitespaces)
            .components(separatedBy: .whitespaces)
            .first ?? ""

        let clockParts = token.components(separatedBy: ":")
        guard (2...3).contains(clockParts.count) else { return nil }

        let secondField = clockParts.last!.replacingOccurrences(of: ",", with: ".")
        let secondParts = secondField.components(separatedBy: ".")
        guard let seconds = Double(secondParts[0]) else { return nil }

        var milliseconds = 0.0
        if secondParts.count > 1 {
            let padded = secondParts[1].padding(toLength: 3, withPad: "0", startingAt: 0)
            guard let value = Double(padded) else { return nil }
            milliseconds = value / 1000
        }

        var hours = 0.0
        var minutes = 0.0
        if clockParts.count == 3 {
            guard let h = Double(clockParts[0]), let m = Double(clockParts[1]) else { return nil }
            hours = h
            minutes = m
        } else {
            guard let m = Double(clockParts[0]) else { return nil }
            minutes = m
        }

        return hours * 3600 + minutes * 60 + seconds + milliseconds
    }

    // MARK: - 文字清理

    /// 移除 `<i>`、`<font>` 等 HTML 標籤與 `{\an8}` 這類 ASS 樣式標籤。
    private static func cleanText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 編碼

    /// 依序嘗試常見編碼：UTF-8 → UTF-16（含 BOM）→ Big5 → GB18030 → Shift-JIS → Latin-1。
    private static func decode(_ data: Data) -> String? {
        if let string = String(data: data, encoding: .utf8) {
            return string
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let string = String(data: data, encoding: .utf16) {
            return string
        }
        for cfEncoding in [CFStringEncodings.big5, .GB_18030_2000, .shiftJIS] {
            let encoding = String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEncoding.rawValue))
            )
            if let string = String(data: data, encoding: encoding) {
                return string
            }
        }
        return String(data: data, encoding: .isoLatin1)
    }
}
