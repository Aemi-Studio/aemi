// Trims without Foundation's `trimmingCharacters(in:)`, which on Linux links corelibs Foundation and its ICU (about
// 51 MiB). Promoted from AnalyzerKit's `SymbolFacts`, with the private copies in fcheck, swift-search and AnalyzerKit's
// command line and project model.

extension StringProtocol {
    /// The characters between the first and the last one that `isTrimmed` rejects, without a copy.
    /// - Complexity: O(*n*) in the characters trimmed.
    @inlinable
    public func trimming(while isTrimmed: (Character) throws -> Bool) rethrows -> SubSequence {
        guard let first = try firstIndex(where: { try !isTrimmed($0) }) else { return self[endIndex...] }
        let last = try lastIndex(where: { try !isTrimmed($0) }) ?? first
        return self[first ... last]
    }

    /// Without spaces and horizontal tabs at either end; line breaks stay. Foundation's `.whitespaces` also trims the
    /// other Unicode space separators, which source text does not use between tokens.
    @inlinable
    public var trimmedHorizontalWhitespace: String { String(trimming { $0 == " " || $0 == "\t" }) }

    /// Without white space or line breaks at either end, as `Character.isWhitespace` decides: what Foundation's
    /// `.whitespacesAndNewlines` trims.
    @inlinable
    public var trimmedWhitespaceAndNewlines: String { String(trimming(while: \.isWhitespace)) }
}
