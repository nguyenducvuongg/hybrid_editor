import Foundation

/// Shared Vietnamese diacritics + `đ/Đ` normalizer and safe FTS5 query builder.
/// Reused by both `BRollFTSIndex` and the unified `AssetDatabase` (`specs/012`).
enum VietnameseTextNormalizer: Sendable {
    /// Normalizes Vietnamese text (including `đ`/`Đ` -> `d`) to lowercase ASCII-folded search tokens.
    static func fold(_ input: String) -> String {
        let mapped = input
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
        return mapped
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
    }

    /// Sanitizes arbitrary user/agent queries into safe FTS5 MATCH tokens (`"tok"* OR ...`).
    static func safeFTSQuery(_ rawQuery: String) -> String? {
        let rawTokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !rawTokens.isEmpty else { return nil }

        var seen = Set<String>()
        var clauses: [String] = []
        for token in rawTokens {
            for variant in [token, fold(token)] where !variant.isEmpty {
                let sanitized = variant.replacingOccurrences(of: "\"", with: "")
                guard !sanitized.isEmpty, seen.insert(sanitized).inserted else { continue }
                clauses.append("\"\(sanitized)\"*")
            }
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: " OR ")
    }
}
