import Foundation

public struct PutioFileRowModel: Equatable, Sendable {
  public enum Kind: CaseIterable, Sendable {
    case folder
    case video
    case audio
    case image
    case pdf
    case text
    case archive
    case file
  }

  public let name: String
  public let kind: Kind
  public let locationText: String?
  public let sizeText: String?
  public let dateText: String?
  public let dateNumerals: [String]
  public let secondaryText: String?
  public let isOnDevice: Bool
  public let isWatched: Bool
  public let showsDisclosure: Bool
  public let downloadState: PutioDownloadState

  public init(
    name: String,
    kind: Kind,
    locationText: String? = nil,
    sizeText: String? = nil,
    dateText: String? = nil,
    dateNumerals: [String] = [],
    secondaryText: String? = nil,
    isOnDevice: Bool = false,
    isWatched: Bool = false,
    showsDisclosure: Bool = true,
    downloadState: PutioDownloadState = .idle
  ) {
    self.name = name
    self.kind = kind
    self.locationText = locationText
    self.sizeText = sizeText
    self.dateText = dateText
    self.dateNumerals = dateNumerals
    self.secondaryText = secondaryText
    self.isOnDevice = isOnDevice
    self.isWatched = isWatched
    self.showsDisclosure = showsDisclosure
    self.downloadState = downloadState
  }

  public static func sizeText(bytes: Int64, locale: Locale = .current) -> String {
    guard bytes > 0 else { return "0 B" }
    #if os(tvOS)
      if bytes < 1_000 { return "\(bytes.formatted(.number.locale(locale))) B" }
    #endif
    return oneDecimal(bytes).formatted(ByteCountFormatStyle(style: .file, locale: locale))
  }

  private static func oneDecimal(_ bytes: Int64) -> Int64 {
    #if os(tvOS)
      return bytes
    #else
      let step: Int64 =
        switch bytes {
        case 999_950_000_000...: 100_000_000_000
        case 999_950_000...: 100_000_000
        default: 1
        }
      return (bytes + step / 2) / step * step
    #endif
  }

  package var icon: PutioIcon { kind.icon }

  #if os(tvOS)
    package var detailText: String? {
      let parts = [sizeText, dateText].compactMap { $0 }
      return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
  #endif
}

extension PutioFileRowModel.Kind {
  public var icon: PutioIcon {
    #if os(tvOS)
      switch self {
      case .folder: .folderFill
      case .video: .fileVideo
      case .audio: .fileAudio
      case .image: .image
      case .pdf, .text, .archive, .file: .file
      }
    #else
      switch self {
      case .folder: .folderFill
      case .video: .fileVideoFill
      case .audio: .fileAudioFill
      case .image: .fileImageFill
      case .pdf: .filePdfFill
      case .text: .fileTextFill
      case .archive: .fileZipFill
      case .file: .fileFill
      }
    #endif
  }
}
