import Foundation
import ImageIO
import NowPlaying

extension Artwork {
  nonisolated static func podcastCover(_ urlString: String?) -> Artwork? {
    guard let urlString, let url = URL(string: urlString) else { return nil }
    return Artwork(id: urlString) { size in
      let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
      let (data, _) = try await URLSession.shared.data(for: request)
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(
          source, 0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height, 512),
          ] as CFDictionary)
      else { throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable }
      return try ArtworkRepresentation(cgImage: image)
    }
  }
}
