import Foundation

/// A UIKit caret is a UTF-16 offset. Keep the entire matching word so a
/// correction in its middle doesn't leave the old ending behind.
struct SeedWordCompletion {
    let source: String
    let range: Range<String.Index>
    let suggestions: [String]

    init?(_ source: String, cursor: Int, wordlist: [String] = SeedPhrase.wordlist) {
        guard source.utf8.count <= 1024, (0...source.utf16.count).contains(cursor),
              let caret = String.Index(source.utf16.index(source.utf16.startIndex, offsetBy: cursor), within: source)
        else { return nil }
        let start = source[..<caret].lastIndex(where: \.isWhitespace).map { source.index(after: $0) } ?? source.startIndex
        let end = source[caret...].firstIndex(where: \.isWhitespace) ?? source.endIndex
        let prefix = source[start..<caret]
        guard !prefix.isEmpty, prefix.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        let word = source[start..<end]
        let options = wordlist.lazy.filter { candidate in
            candidate.hasPrefix(prefix) && (prefix != word || candidate != prefix)
        }.prefix(4)
        self.source = source
        self.range = start..<end
        self.suggestions = Array(options)
        if suggestions.isEmpty { return nil }
    }

    func complete(_ word: String) -> (text: String, cursor: Int)? {
        guard suggestions.contains(word) else { return nil }
        let replacement = word + (range.upperBound == source.endIndex ? " " : "")
        let offset = source[..<range.lowerBound].utf16.count + replacement.utf16.count
        return (source.replacingCharacters(in: range, with: replacement), offset)
    }
}
