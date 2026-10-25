import CoreGraphics
import Foundation

/// One rectangle of the treemap: a file or folder, and (for a big enough folder) the biggest things inside it.
struct TreemapTile {
    let node: DiskNode
    var rect: CGRect
    /// 0 for the folder being shown, 1 for what's inside a tile.
    var level: Int
    /// Space at the top of a folder tile for its name.
    var header: CGFloat = 0
    var inner: [TreemapTile] = []
}

enum TreemapLayout {
    static let gap: CGFloat = 2.5
    static let headerHeight: CGFloat = 17

    /// Lays out the children of `folder` to fill `rect`. Folders big enough to read show what's inside them too.
    static func layout(_ folder: DiskNode, in rect: CGRect, nested: Bool = true) -> [TreemapTile] {
        let nodes = folder.children.filter { $0.size > 0 }
        var tiles = squarify(nodes, in: rect.insetBy(dx: 0.5, dy: 0.5)).map { TreemapTile(node: $0.node, rect: $0.rect, level: 0) }
        guard nested else { return tiles }
        for i in tiles.indices {
            let node = tiles[i].node
            let r = tiles[i].rect
            guard node.isDirectory, !node.children.isEmpty, r.width >= 96, r.height >= 64 else { continue }
            tiles[i].header = headerHeight
            let content = CGRect(x: r.minX + 3, y: r.minY + headerHeight, width: r.width - 6, height: r.height - headerHeight - 3)
            guard content.width > 24, content.height > 16 else { continue }
            tiles[i].inner = squarify(node.children.filter { $0.size > 0 }, in: content)
                .map { TreemapTile(node: $0.node, rect: $0.rect, level: 1) }
        }
        return tiles
    }

    /// The deepest tile under a point.
    static func hit(_ tiles: [TreemapTile], at point: CGPoint) -> TreemapTile? {
        for tile in tiles where tile.rect.contains(point) {
            for inner in tile.inner where inner.rect.contains(point) { return inner }
            return tile
        }
        return nil
    }

    // MARK: Squarified treemap (Bruls, Huizing, van Wijk)

    private static func squarify(_ nodes: [DiskNode], in rect: CGRect) -> [(node: DiskNode, rect: CGRect)] {
        let items = nodes.filter { $0.size > 0 }.sorted { $0.size > $1.size }.prefix(600)
        let total = items.reduce(0.0) { $0 + Double($1.size) }
        guard total > 0, rect.width > 1, rect.height > 1 else { return [] }
        let scale = Double(rect.width * rect.height) / total
        let areas = items.map { Double($0.size) * scale }
        var result: [(DiskNode, CGRect)] = []
        var free = rect
        var start = 0
        let list = Array(items)

        func worst(_ row: ArraySlice<Double>, side: Double) -> Double {
            let sum = row.reduce(0, +)
            guard let maxA = row.max(), let minA = row.min(), sum > 0, side > 0 else { return .infinity }
            return max(side * side * maxA / (sum * sum), sum * sum / (side * side * minA))
        }

        while start < list.count {
            let side = Double(min(free.width, free.height))
            var end = start + 1
            while end < list.count, worst(areas[start...end], side: side) <= worst(areas[start..<end], side: side) { end += 1 }
            let row = areas[start..<end]
            let sum = row.reduce(0, +)
            let horizontal = free.width >= free.height
            let thickness = CGFloat(sum / side)
            var offset: CGFloat = 0
            for i in start..<end {
                let length = CGFloat(areas[i] / sum * side)
                let r = horizontal
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness)
                result.append((list[i], r))
                offset += length
            }
            if horizontal { free = CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height) }
            else { free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness)) }
            start = end
            if free.width < 0.5 || free.height < 0.5 { break }
        }
        return result
    }
}
