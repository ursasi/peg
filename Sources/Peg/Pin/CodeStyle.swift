import AppKit

/// The look of a pinned piece of text: a dark code window in the One Dark family
/// so pasted code and terminal output read cleanly.
enum CodeStyle {
    static let background = NSColor(calibratedRed: 0.114, green: 0.118, blue: 0.129, alpha: 1)
    static let border = NSColor.white.withAlphaComponent(0.10)
    static let plain = NSColor(calibratedRed: 0.84, green: 0.86, blue: 0.88, alpha: 1)
    static let gutter = NSColor(calibratedWhite: 1, alpha: 0.25)
    static let keyword = NSColor(calibratedRed: 0.78, green: 0.53, blue: 0.86, alpha: 1)
    static let type = NSColor(calibratedRed: 0.34, green: 0.80, blue: 0.71, alpha: 1)
    static let string = NSColor(calibratedRed: 0.90, green: 0.62, blue: 0.48, alpha: 1)
    static let number = NSColor(calibratedRed: 0.83, green: 0.86, blue: 0.60, alpha: 1)
    static let comment = NSColor(calibratedRed: 0.48, green: 0.54, blue: 0.60, alpha: 1)

    static let trafficLights = [
        NSColor(calibratedRed: 1.00, green: 0.37, blue: 0.34, alpha: 1),
        NSColor(calibratedRed: 1.00, green: 0.74, blue: 0.18, alpha: 1),
        NSColor(calibratedRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)
    ]

    static func font(size: CGFloat) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func lineHeight(size: CGFloat) -> CGFloat {
        let font = font(size: size)
        return (font.ascender - font.descender + font.leading).rounded() + 3
    }

    private static let keywords: [String] = [
        "if", "else", "elif", "for", "while", "return", "func", "function", "fn", "class",
        "struct", "enum", "import", "export", "from", "let", "var", "const", "public", "private",
        "protected", "internal", "fileprivate", "static", "final", "void", "int", "bool", "float",
        "double", "char", "self", "super", "this", "new", "def", "lambda", "yield", "async",
        "await", "try", "catch", "except", "finally", "throw", "throws", "raise", "switch",
        "match", "case", "default", "break", "continue", "guard", "defer", "nil", "null", "None",
        "true", "false", "True", "False", "in", "is", "as", "not", "and", "or", "with", "init",
        "override", "protocol", "interface", "type", "typealias", "extension", "impl", "trait",
        "mut", "pub", "use", "mod", "typedef", "namespace", "template", "typename", "explicit",
        "operator", "virtual", "inline", "sizeof", "using", "package", "end", "then", "do",
        "select", "where", "mutating", "nonisolated", "weak", "unowned"
    ].sorted { $0.count > $1.count }

    /// Single precompiled tokenizer regex so:
    /// 1) Strings protect `//` inside URLs (`"https://..."` stays string-colored),
    /// 2) Comments protect keywords/numbers inside comments,
    /// 3) Zero regex recompilation on zoom ticks.
    private static let tokenRegex: NSRegularExpression? = {
        let kw = keywords.joined(separator: "|")
        // Group 1: strings (double, single, backtick)
        let strings = #"("(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`(?:[^`\\]|\\.)*`)"#
        // Group 2: comments (/*...*/, //..., or shell/python #... not matching CSS hex colors)
        let comments = #"(/\*[\s\S]*?\*/|//[^\n]*|(?:^|(?<=[\s(,;]))#(?!(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})\b)[^\n]*)"#
        // Group 3: numbers (hex or decimal)
        let numbers = #"(\b0[xX][0-9A-Fa-f_]+\b|\b\d+(?:\.\d+)?\b)"#
        // Group 4: keywords
        let keywordGroup = "(\\b(?:\(kw))\\b)"
        // Group 5: PascalCase types
        let types = #"(\b[A-Z][A-Za-z0-9_]*\b)"#
        let pattern = "\(strings)|\(comments)|\(numbers)|\(keywordGroup)|\(types)"
        return try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }()

    /// Applies syntax highlighting in a single linear pass.
    static func highlight(_ code: String, size: CGFloat) -> NSAttributedString {
        let font = font(size: size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight(size: size)
        paragraph.maximumLineHeight = lineHeight(size: size)
        paragraph.lineBreakMode = .byWordWrapping

        let base: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: plain,
            .paragraphStyle: paragraph
        ]
        let result = NSMutableAttributedString(string: code, attributes: base)
        let ns = code as NSString
        guard ns.length <= 200_000, let regex = tokenRegex else { return result }

        let fullRange = NSRange(location: 0, length: ns.length)
        regex.enumerateMatches(in: code, options: [], range: fullRange) { match, _, _ in
            guard let match else { return }
            let colour: NSColor
            if match.range(at: 1).location != NSNotFound {
                colour = string
            } else if match.range(at: 2).location != NSNotFound {
                colour = comment
            } else if match.range(at: 3).location != NSNotFound {
                colour = number
            } else if match.range(at: 4).location != NSNotFound {
                colour = keyword
            } else if match.range(at: 5).location != NSNotFound {
                colour = type
            } else {
                return
            }
            result.addAttribute(.foregroundColor, value: colour, range: match.range)
        }
        return result
    }
}
