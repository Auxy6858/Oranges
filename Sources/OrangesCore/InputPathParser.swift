import Foundation

public enum InputPathParser {
    public static func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }

        if value.count >= 2 {
            if value.hasPrefix("'"), value.hasSuffix("'") {
                value = String(value.dropFirst().dropLast())
                value = value.replacingOccurrences(of: "'\\''", with: "'")
                return NSString(string: value).expandingTildeInPath
            }
            if value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
                value = unescape(value, onlyQuoteAndBackslash: true)
                return NSString(string: value).expandingTildeInPath
            }
        }

        value = unescape(value, onlyQuoteAndBackslash: false)
        return NSString(string: value).expandingTildeInPath
    }

    private static func unescape(_ input: String, onlyQuoteAndBackslash: Bool) -> String {
        var output = ""
        output.reserveCapacity(input.count)

        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\", i + 1 < chars.count {
                let next = chars[i + 1]
                if onlyQuoteAndBackslash {
                    if next == "\"" || next == "\\" || next == "$" || next == "`" {
                        output.append(next)
                        i += 2
                        continue
                    }
                } else {
                    output.append(next)
                    i += 2
                    continue
                }
            }
            output.append(ch)
            i += 1
        }
        return output
    }
}
