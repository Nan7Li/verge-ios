import Foundation

struct ByteText: Equatable { var number: String; var unit: String; var text: String { "\(number) \(unit)" } }

func bytes(_ count: Int) -> ByteText {
    var value = Double(max(0, count)), index = 0
    let units = ["B", "KB", "MB", "GB", "TB"]
    while value >= 1000, index < units.count - 1 { value /= 1024; index += 1 }
    let digits = index == 0 || value >= 100 ? 0 : 1
    return ByteText(number: String(format: "%.\(digits)f", value), unit: units[index])
}
func rate(_ count: Int) -> ByteText { var text = bytes(count); text.unit += "/s"; return text }

/// The chart's vertical scale: starts at 0 and ends on a round number above the peak.
struct ChartScale: Equatable {
    var unit: String
    var divisor: Double
    var top: Double
    static let steps = 4

    init(peak: Int) {
        let peak = Double(max(peak, 1024))
        (unit, divisor) = peak >= 1_073_741_824 ? ("GB/s", 1_073_741_824) : peak >= 1_048_576 ? ("MB/s", 1_048_576) : ("KB/s", 1024)
        let wanted = peak / divisor * 1.05 / Double(Self.steps)
        let size = pow(10, floor(log10(wanted)))
        let step = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].map { $0 * size }.first { $0 >= wanted } ?? size * 10
        top = step * Double(Self.steps)
    }

    var labels: [String] {
        (0...Self.steps).map { index in
            let value = top * Double(index) / Double(Self.steps)
            return value == value.rounded() ? String(Int(value)) : String(format: value < 1 ? "%.2f" : "%.1f", value)
        }
    }
    func height(_ value: Int) -> Double { min(1, max(0, Double(value) / divisor / top)) }
}

/// Slopes for a smooth line that never goes above or below its measured points (monotone cubic).
func slopes(_ values: [Double]) -> [Double] {
    guard values.count > 1 else { return values.map { _ in 0 } }
    let steps = zip(values.dropFirst(), values).map(-)
    return values.indices.map { index in
        guard index > 0, index < steps.count else { return 0 }
        let (before, after) = (steps[index - 1], steps[index])
        return before * after <= 0 ? 0 : 2 * before * after / (before + after)
    }
}
