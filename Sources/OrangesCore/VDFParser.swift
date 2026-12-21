import Foundation

public enum VDFParser {
    public indirect enum Value: Equatable, Sendable {
        case string(String)
        case object([String: Value])

        public var stringValue: String? {
            if case .string(let s) = self { return s }
            return nil
        }

        public var objectValue: [String: Value]? {
            if case .object(let o) = self { return o }
            return nil
        }

        public subscript(_ key: String) -> Value? {
            guard case .object(let dict) = self else { return nil }
            if let exact = dict[key] { return exact }
            return dict.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
        }
    }

    public static func parse(_ text: String) -> [String: Value] {
        let tokens = tokenize(text)
        var index = 0
        return parseObject(tokens: tokens, index: &index)
    }

    public static func value(forKey key: String, in dict: [String: Value]) -> Value? {
        if let exact = dict[key] { return exact }
        return dict.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    private enum Token: Equatable {
        case string(String)
        case openBrace
        case closeBrace
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                i += 2
                while i < chars.count, chars[i] != "\n" {
                    i += 1
                }
                continue
            }
            if c == "{" {
                tokens.append(.openBrace)
                i += 1
                continue
            }
            if c == "}" {
                tokens.append(.closeBrace)
                i += 1
                continue
            }
            if c == "\"" {
                i += 1
                var value = ""
                while i < chars.count {
                    let ch = chars[i]
                    if ch == "\\", i + 1 < chars.count {
                        let next = chars[i + 1]
                        switch next {
                        case "\"": value.append("\"")
                        case "\\": value.append("\\")
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        default: value.append(next)
                        }
                        i += 2
                        continue
                    }
                    if ch == "\"" {
                        i += 1
                        break
                    }
                    value.append(ch)
                    i += 1
                }
                tokens.append(.string(value))
                continue
            }

            var value = ""
            while i < chars.count, !chars[i].isWhitespace, chars[i] != "{", chars[i] != "}" {
                value.append(chars[i])
                i += 1
            }
            if !value.isEmpty {
                tokens.append(.string(value))
            }
        }

        return tokens
    }

    private static func parseObject(tokens: [Token], index: inout Int) -> [String: Value] {
        var result: [String: Value] = [:]

        while index < tokens.count {
            let token = tokens[index]
            if token == .closeBrace {
                index += 1
                break
            }
            guard case .string(let key) = token else {
                index += 1
                continue
            }
            index += 1
            guard index < tokens.count else { break }

            switch tokens[index] {
            case .string(let val):
                result[key] = .string(val)
                index += 1
            case .openBrace:
                index += 1
                result[key] = .object(parseObject(tokens: tokens, index: &index))
            case .closeBrace:
                break
            }
        }

        return result
    }
}
