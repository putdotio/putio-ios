import Foundation

public struct PutioFileNameParts: Equatable, Sendable {
  public let lead: String
  public let middle: String
  public let tail: String
  public let episode: String

  public init?(_ name: String) {
    guard let marker = name.firstMatch(of: #/[Ss]\d{1,2}[Ee]\d{1,3}/#) else { return nil }
    let rest = name[marker.range.upperBound...]
    let tailStart =
      rest.lastIndex(of: "-").map(rest.index(after:))
      ?? rest.lastIndex(of: ".")
      ?? rest.endIndex
    lead = String(name[..<marker.range.upperBound])
    episode = String(marker.output)
    middle = String(rest[..<tailStart])
    tail = String(rest[tailStart...])
  }

  public var name: String { lead + middle + tail }

  public var shortenings: [String] {
    let ellipsis = "…"
    let middles = (0..<middle.count).reversed().map {
      lead + middle.prefix($0) + ellipsis + tail
    }
    let tails = (1..<max(tail.count, 1)).reversed().map {
      lead + ellipsis + tail.suffix($0)
    }
    let leadOnly: [String] = tail.isEmpty ? [] : [lead + ellipsis]
    let series = lead.dropLast(episode.count)
    let seriesCuts: [String] = (1..<max(series.count, 1)).reversed().map {
      String(series.prefix($0)) + ellipsis + episode
    }
    return [name] + middles + tails + leadOnly + seriesCuts + [ellipsis + episode]
  }
}
