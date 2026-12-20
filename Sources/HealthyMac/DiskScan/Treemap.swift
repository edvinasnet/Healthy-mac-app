import CoreGraphics

/// Squarified treemap: splits a rectangle into tiles whose areas follow the given values,
/// keeping every tile as close to a square as possible so labels fit.
enum Treemap {
    /// - Parameter values: sizes, largest first. Zero or negative values get an empty rectangle.
    /// - Returns: one rectangle per value, in the same order.
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0) { $0 + max($1, 0) }
        guard total > 0, rect.width > 0, rect.height > 0 else { return result }

        let scale = Double(rect.width * rect.height) / total
        let areas = values.map { max($0, 0) * scale }
        var free = rect
        var start = 0

        while start < areas.count {
            // Tiles are stacked along the shorter side of the free space. Keep adding tiles
            // to the row while that makes the worst tile in it more square.
            let side = Double(min(free.width, free.height))
            var end = start
            var sum = 0.0
            var best = Double.infinity
            var smallest = Double.infinity
            var largest = 0.0
            while end < areas.count {
                let area = areas[end]
                let rowSum = sum + area
                let ratio = worstRatio(
                    smallest: min(smallest, area), largest: max(largest, area), sum: rowSum, side: side)
                if end > start, ratio > best { break }
                best = ratio
                sum = rowSum
                smallest = min(smallest, area)
                largest = max(largest, area)
                end += 1
            }

            let thickness = side > 0 ? sum / side : 0
            let horizontalSplit = free.width >= free.height   // the row is a column on the left
            var offset = 0.0
            for index in start..<end {
                let length = thickness > 0 ? areas[index] / thickness : 0
                result[index] = horizontalSplit
                    ? CGRect(x: Double(free.minX), y: Double(free.minY) + offset, width: thickness, height: length)
                    : CGRect(x: Double(free.minX) + offset, y: Double(free.minY), width: length, height: thickness)
                offset += length
            }
            free = horizontalSplit
                ? CGRect(x: Double(free.minX) + thickness, y: Double(free.minY),
                         width: max(0, Double(free.width) - thickness), height: Double(free.height))
                : CGRect(x: Double(free.minX), y: Double(free.minY) + thickness,
                         width: Double(free.width), height: max(0, Double(free.height) - thickness))
            start = end
        }
        return result
    }

    /// Largest width:height (or height:width) ratio among the tiles of a row.
    private static func worstRatio(smallest: Double, largest: Double, sum: Double, side: Double) -> Double {
        guard smallest > 0, sum > 0, side > 0 else { return .infinity }
        let side2 = side * side
        let sum2 = sum * sum
        return max(side2 * largest / sum2, sum2 / (side2 * smallest))
    }
}
