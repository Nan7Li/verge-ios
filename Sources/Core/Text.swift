import Foundation

/// Text shown to people. The Traditional Chinese in the source is the lookup key; en.lproj and
/// zh-Hans.lproj hold the translations. Interpolated values become {0}, {1}… so a translation may reorder them.
struct LocalizedKey: ExpressibleByStringInterpolation {
    struct StringInterpolation: StringInterpolationProtocol {
        var key = "", values: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ literal: String) { key += literal }
        mutating func appendInterpolation<T>(_ value: T) {
            key += "{\(values.count)}"
            values.append(String(describing: value))
        }
    }

    var key: String
    var values: [String] = []
    init(stringLiteral value: String) { key = value }
    init(stringInterpolation: StringInterpolation) { key = stringInterpolation.key; values = stringInterpolation.values }

    func fill(_ template: String) -> String {
        values.enumerated().reduce(template) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
    }
}

func L(_ text: LocalizedKey) -> String { text.fill(Bundle.main.localizedString(forKey: text.key, value: text.key, table: nil)) }
