import Foundation

/// Parses TTML lyrics as Apple Music writes them: a `<p>` per line, with
/// optional timed `<span>`s per word or syllable. Spaces between words are text between spans.
enum TTMLParser {
    struct Document: Equatable {
        let lyrics: Lyrics
        /// When the last line ends.
        let end: TimeInterval?
    }

    /// A pause at least this long between lines gets an empty line, shown as "♪", like LRC files have.
    static let interlude: TimeInterval = 5

    private static let skippedRoles: Set<String> = ["x-translation", "x-roman"]
    private static let backgroundRole = "x-bg"

    private struct Line {
        var begin: TimeInterval?
        var end: TimeInterval?
        var text: String
        var words: [Word]
        /// The `<div>` the line is in, so plain lyrics keep their stanzas.
        var stanza: ObjectIdentifier?
    }

    private struct Word {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
    }

    static func parse(_ data: Data) throws -> Document {
        let root = try Element.parse(data)
        // Only the body: Apple's head carries timed transliterations too.
        guard let body = elements(named: "body", in: root).first else {
            return Document(lyrics: .notFound, end: nil)
        }
        let lines = elements(named: "p", in: body).compactMap(line)
        let end = lines.compactMap { $0.end ?? $0.words.last?.end }.max()
        return Document(lyrics: lyrics(from: lines), end: end)
    }

    private static func lyrics(from lines: [Line]) -> Lyrics {
        guard !lines.isEmpty else { return .notFound }

        guard lines.contains(where: { $0.begin != nil }) else {
            var text = ""
            for (index, line) in lines.enumerated() {
                if index > 0 {
                    text += line.stanza == lines[index - 1].stanza ? "\n" : "\n\n"
                }
                text += line.text
            }
            return .plain(text)
        }

        let timed = lines
            .compactMap { line in line.begin.map { (begin: $0, line: line) } }
            .sorted { $0.begin < $1.begin }
        var result: [LyricLine] = []
        for (index, entry) in timed.enumerated() {
            let words = entry.line.words.map { LyricWord(start: $0.start, end: $0.end, text: $0.text) }
            result.append(LyricLine(id: result.count, time: entry.begin, text: entry.line.text, words: words.isEmpty ? nil : words))

            let end = entry.line.end ?? entry.line.words.last?.end
            if let end, index + 1 < timed.count, timed[index + 1].begin - end >= interlude {
                result.append(LyricLine(id: result.count, time: end, text: ""))
            }
        }
        return .synced(result)
    }

    private static func line(_ paragraph: Element) -> Line? {
        var words: [Word] = []
        collectWords(in: paragraph, into: &words)

        if let first = words.indices.first {
            words[first].text = String(words[first].text.drop { $0.isWhitespace })
        }
        if let last = words.indices.last {
            words[last].text = String(words[last].text.reversed().drop { $0.isWhitespace }.reversed())
        }
        words.removeAll { $0.text.isEmpty }

        let text = words.isEmpty
            ? spokenText(of: paragraph).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            : words.map(\.text).joined()
        guard !text.isEmpty else { return nil }

        return Line(
            begin: time(paragraph, "begin") ?? words.first?.start,
            end: time(paragraph, "end") ?? words.last?.end,
            text: text,
            words: words,
            stanza: paragraph.parent.map(ObjectIdentifier.init)
        )
    }

    private static func collectWords(in element: Element, into words: inout [Word]) {
        for node in element.children {
            guard case .element(let child) = node else {
                if case .text(let text) = node, !words.isEmpty {
                    words[words.count - 1].text += text
                }
                continue
            }
            let role = role(of: child)
            if let role, skippedRoles.contains(role) { continue }
            if role == backgroundRole, let last = words.last, !(last.text.last?.isWhitespace ?? true) {
                words[words.count - 1].text += " "
            }

            if !child.hasElements, let start = time(child, "begin") {
                let text = child.text
                if text.allSatisfy(\.isWhitespace), !words.isEmpty {
                    words[words.count - 1].text += text
                } else {
                    words.append(Word(start: start, end: max(time(child, "end") ?? start, start), text: text))
                }
            } else {
                collectWords(in: child, into: &words)
            }
        }
    }

    /// The text of a line without word timings, leaving out translations and romanizations.
    private static func spokenText(of element: Element) -> String {
        if let role = role(of: element), skippedRoles.contains(role) { return "" }
        return element.children.map { node in
            switch node {
            case .text(let text): text
            case .element(let child): spokenText(of: child)
            }
        }.joined()
    }

    private static func role(of element: Element) -> String? {
        element.attribute("role")
    }

    /// Elements with this local name anywhere under `root`, in document order. Matched by name
    /// alone, since some files reset the default namespace on inner elements.
    private static func elements(named name: String, in root: Element) -> [Element] {
        if root.name == name { return [root] }
        var found: [Element] = []
        func visit(_ element: Element) {
            for case .element(let child) in element.children {
                if child.name == name {
                    found.append(child)
                } else {
                    visit(child)
                }
            }
        }
        visit(root)
        return found
    }

    private static func time(_ element: Element, _ attribute: String) -> TimeInterval? {
        element.attribute(attribute).flatMap(parseTime)
    }

    /// Parses `1:02:03.5`, `02:03.5`, `3.5`, `3.5s` and `3500ms`.
    static func parseTime(_ value: String) -> TimeInterval? {
        var value = value.trimmingCharacters(in: .whitespaces)
        var scale = 1.0
        if value.hasSuffix("ms") {
            value.removeLast(2)
            scale = 0.001
        } else if value.hasSuffix("s") {
            value.removeLast()
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let number = Double(part), number.isFinite, number >= 0 else { return nil }
            seconds = seconds * 60 + number
        }
        return seconds * scale
    }

    // MARK: - XML

    /// A minimal tree. `XMLDocument` drops whitespace-only text, which is how TTML spaces words.
    private final class Element {
        enum Node {
            case text(String)
            case element(Element)
        }

        /// The local name, without a namespace prefix.
        let name: String
        /// Keyed by local name too, since the `ttm:` prefix isn't fixed.
        let attributes: [String: String]
        var children: [Node] = []
        weak var parent: Element?

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        func attribute(_ name: String) -> String? { attributes[name] }

        var hasElements: Bool {
            children.contains { if case .element = $0 { true } else { false } }
        }

        var text: String {
            children.map { node in
                switch node {
                case .text(let text): text
                case .element(let child): child.text
                }
            }.joined()
        }

        static func parse(_ data: Data) throws -> Element {
            let builder = Builder()
            let parser = XMLParser(data: data)
            parser.delegate = builder
            guard parser.parse(), let root = builder.root else {
                throw parser.parserError ?? CocoaError(.fileReadCorruptFile)
            }
            return root
        }

        private static func localName(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        private final class Builder: NSObject, XMLParserDelegate {
            var root: Element?
            private var stack: [Element] = []

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                        qualifiedName: String?, attributes: [String: String]) {
                var local: [String: String] = [:]
                for (key, value) in attributes {
                    local[Element.localName(key)] = value
                }
                let element = Element(name: Element.localName(elementName), attributes: local)
                if let parent = stack.last {
                    element.parent = parent
                    parent.children.append(.element(element))
                } else {
                    root = element
                }
                stack.append(element)
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                        qualifiedName: String?) {
                stack.removeLast()
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                guard let parent = stack.last else { return }
                // The parser can report one text run in pieces.
                if case .text(let previous) = parent.children.last {
                    parent.children[parent.children.count - 1] = .text(previous + string)
                } else {
                    parent.children.append(.text(string))
                }
            }
        }
    }
}
