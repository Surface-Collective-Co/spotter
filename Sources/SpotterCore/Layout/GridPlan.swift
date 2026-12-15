import Foundation

/// How to lay camera tiles out so they fill a window: how many side by side, how wide each one is,
/// and whether they all fit or the area has to scroll.
public struct GridPlan: Equatable, Sendable {
    public let columns: Int
    public let tileWidth: Double
    /// True when every tile fits without scrolling.
    public let fits: Bool

    /// - Parameters:
    ///   - count: number of tiles.
    ///   - width, height: the space available.
    ///   - spacing: gap between tiles.
    ///   - chrome: the height of everything in a tile apart from the picture.
    ///   - padding: how much wider a tile is than its picture.
    ///   - aspect: the picture's width / height.
    ///   - minTileWidth: below this the tiles stop shrinking and the area scrolls instead.
    public static func best(count: Int, width: Double, height: Double, spacing: Double = 14,
                            chrome: Double, padding: Double = 24, aspect: Double = 16.0 / 9.0,
                            minTileWidth: Double = 220) -> GridPlan {
        guard count > 0, width > 0 else { return GridPlan(columns: 1, tileWidth: max(width, 0), fits: true) }

        func widthLimit(_ cols: Int) -> Double { (width - Double(cols - 1) * spacing) / Double(cols) }

        var bestCols = 1
        var bestWidth = -Double.infinity
        for cols in 1...count {
            let rows = Double((count + cols - 1) / cols)
            let rowHeight = (height - (rows - 1) * spacing) / rows
            let heightLimit = (rowHeight - chrome) * aspect + padding
            let w = min(widthLimit(cols), heightLimit)
            if w > bestWidth + 0.5 {
                bestWidth = w
                bestCols = cols
            }
        }
        if bestWidth >= minTileWidth {
            return GridPlan(columns: bestCols, tileWidth: bestWidth.rounded(.down), fits: true)
        }

        // Too small to show them all: keep tiles readable and scroll up and down.
        let cols = min(count, max(1, Int((width + spacing) / (minTileWidth + spacing))))
        return GridPlan(columns: cols, tileWidth: widthLimit(cols).rounded(.down), fits: false)
    }
}
