import PutioCore
import SwiftUI
import UIKit

typealias TVBackdropLoad = @MainActor @Sendable () async -> UIImage?

struct TVPlaybackBackdrop: View {
  let load: TVBackdropLoad?
  @State private var image: UIImage?

  var body: some View {
    TVResumePromptLayout.backdrop
      .overlay {
        if let image {
          Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .blur(radius: TVPlaybackBackdropLayout.blur, opaque: true)
            .overlay(Color.black.opacity(TVPlaybackBackdropLayout.dim))
            .accessibilityHidden(true)
        }
      }
      .clipped()
      .ignoresSafeArea()
      .accessibilityElement()
      .accessibilityIdentifier("video.backdrop")
      .accessibilityValue(Text(verbatim: image == nil ? "plain" : "screenshot"))
      .task {
        guard image == nil, let load else { return }
        image = await load()
      }
  }
}

enum TVPlaybackBackdropLayout {
  static let blur: CGFloat = 40
  static let dim = 0.68
  static let pixelSize = CGSize(width: 1920, height: 1080)
}

enum TVImageLoader {
  static let maximumBytes = 8 << 20
  private static let session = URLSession(configuration: .ephemeral)

  static func image(_ url: URL) async -> UIImage? {
    guard let (data, response) = try? await session.data(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maximumBytes,
      let image = UIImage(data: data)
    else { return nil }
    return await image.byPreparingThumbnail(ofSize: TVPlaybackBackdropLayout.pixelSize) ?? image
  }
}
