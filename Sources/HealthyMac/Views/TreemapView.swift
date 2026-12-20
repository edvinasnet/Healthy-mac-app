import SwiftUI

/// The contents of one folder drawn as tiles sized by disk use.
struct TreemapView: View {
    let node: DirNode
    /// Opens a folder tile.
    let open: (DirNode) -> Void
    /// Context menu for a tile (same actions as a list row).
    let menu: (DirNode) -> AnyView

    private struct Tile: Identifiable {
        let id: Int
        let node: DirNode?      // nil = everything too small to draw on its own
        let size: Int64
        let count: Int
    }

    /// Children worth a tile of their own; the rest share one "N smaller items" tile.
    private var tiles: [Tile] {
        let total = max(node.size, 1)
        let sorted = node.children.sorted { $0.size > $1.size }
        var shown: [DirNode] = []
        for child in sorted where shown.count < 40 && Double(child.size) / Double(total) >= 0.004 {
            shown.append(child)
        }
        var tiles = shown.enumerated().map { Tile(id: $0.offset, node: $0.element, size: $0.element.size, count: 1) }
        let rest = node.size - shown.reduce(0) { $0 + $1.size }
        let restCount = node.children.count - shown.count + node.hiddenCount
        if rest > 0, restCount > 0 {
            tiles.append(Tile(id: -1, node: nil, size: rest, count: restCount))
            tiles.sort { $0.size > $1.size }
        }
        return tiles
    }

    var body: some View {
        let tiles = tiles
        GeometryReader { geo in
            let rects = Treemap.layout(tiles.map { Double($0.size) }, in: CGRect(origin: .zero, size: geo.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    let rect = rects[index].insetBy(dx: 1.5, dy: 1.5)
                    if rect.width > 1, rect.height > 1 {
                        TileView(node: tile.node, size: tile.size, count: tile.count, share: share(tile), open: open, menu: menu)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
        }
        .padding(8)
        .overlay {
            if tiles.isEmpty {
                ContentUnavailableView("Empty folder", systemImage: "folder")
            }
        }
    }

    private func share(_ tile: Tile) -> Double {
        node.size > 0 ? Double(tile.size) / Double(node.size) : 0
    }
}

private struct TileView: View {
    let node: DirNode?
    let size: Int64
    let count: Int
    let share: Double
    let open: (DirNode) -> Void
    let menu: (DirNode) -> AnyView
    @State private var hovering = false

    private var canOpen: Bool {
        guard let node else { return false }
        return !node.isFile && node.junk == nil && (!node.children.isEmpty || node.hiddenCount > 0)
    }

    /// Hue says what the tile is; strength says how much of the folder it takes.
    private var color: Color {
        guard let node else { return .gray }
        if node.junk != nil { return .purple }
        return node.isFile ? .teal : (share > 0.5 ? .orange : .accentColor)
    }

    private var symbol: String {
        guard let node else { return "square.grid.2x2" }
        return node.isFile ? "doc" : "folder"
    }

    private var title: String { node?.name ?? "\(count.formatted()) smaller items" }

    var body: some View {
        GeometryReader { geo in
            let roomy = geo.size.width >= 84 && geo.size.height >= 44
            let fits = geo.size.width >= 48 && geo.size.height >= 20
            ZStack {
                RoundedRectangle(cornerRadius: min(8, min(geo.size.width, geo.size.height) / 4))
                    .fill(color.opacity((node == nil ? 0.14 : 0.16 + 0.5 * min(share, 1)) + (hovering ? 0.12 : 0)))
                if roomy {
                    VStack(spacing: 3) {
                        Label(title, systemImage: symbol)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(FileSize.format(size))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let junk = node?.junk, geo.size.height >= 70 { Badge(text: junk.kind, color: .purple) }
                    }
                    .padding(.horizontal, 6)
                } else if fits {
                    Text(node?.name ?? "+\(count.formatted())")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 4)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if let node, canOpen { open(node) } }
        .contextMenu { if let node { menu(node) } }
        .help(helpText)
        .accessibilityElement()
        .accessibilityLabel("\(title), \(FileSize.format(size))")
        .accessibilityAddTraits(canOpen ? .isButton : [])
    }

    private var helpText: String {
        let percent = String(format: "%.1f%%", share * 100)
        guard let node else { return "\(title) · \(FileSize.format(size)) · \(percent)" }
        return "\(node.path)\n\(FileSize.format(size)) · \(percent)" + (canOpen ? "\nClick to open" : "")
    }
}
