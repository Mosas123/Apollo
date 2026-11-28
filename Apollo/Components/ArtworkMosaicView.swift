import SwiftUI

/// Collage used when a playlist has no high-resolution cover. Two and three
/// covers get their own layouts; four uses the classic 2×2 grid.
struct ArtworkMosaicView: View {
    var urls: [String]
    var size: CGFloat = 200
    var onImageLoaded: ((UIImage) -> Void)? = nil

    private var tiles: [String] {
        var seen = Set<String>()
        return urls.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(4).map { $0 }
    }

    var body: some View {
        Group {
            switch tiles.count {
            case 0:
                Color.clear
            case 1:
                tile(tiles[0], index: 0)
                    .frame(width: size, height: size)
            case 2:
                HStack(spacing: 3) {
                    tile(tiles[0], index: 0)
                        .frame(width: (size - 3) / 2, height: size)
                    tile(tiles[1], index: 1)
                        .frame(width: (size - 3) / 2, height: size)
                }
            case 3:
                HStack(spacing: 3) {
                    tile(tiles[0], index: 0)
                        .frame(width: size * 0.66 - 1, height: size)
                    VStack(spacing: 3) {
                        tile(tiles[1], index: 1)
                            .frame(height: (size - 3) / 2)
                        tile(tiles[2], index: 2)
                            .frame(height: (size - 3) / 2)
                    }
                }
            default:
                VStack(spacing: 3) {
                    HStack(spacing: 3) {
                        tile(tiles[0], index: 0)
                            .frame(width: (size - 3) / 2, height: (size - 3) / 2)
                        tile(tiles[1], index: 1)
                            .frame(width: (size - 3) / 2, height: (size - 3) / 2)
                    }
                    HStack(spacing: 3) {
                        tile(tiles[2], index: 2)
                            .frame(width: (size - 3) / 2, height: (size - 3) / 2)
                        tile(tiles[3], index: 3)
                            .frame(width: (size - 3) / 2, height: (size - 3) / 2)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
    }

    private func tile(_ url: String, index: Int) -> some View {
        AsyncImageView(url: url, onImageLoaded: index == 0 ? onImageLoaded : nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
