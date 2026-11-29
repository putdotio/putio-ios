import Foundation

/// One paragraph of a bundled license, reflowed from the file's hard line
/// breaks for display.
public struct PutioLicenseParagraph: Equatable, Identifiable, Sendable {
  public let id: Int
  public let text: String
  public let isHeading: Bool
}

/// The verbatim license files a notice bundles, read as paragraphs.
public enum PutioLicenseText {
  static let headingIndent = 8
  static let headingLength = 72
  static let headingBlockLines = 3

  public static func load(
    _ notice: PutioLicenseNotice, bundle: Bundle = .main
  ) -> [PutioLicenseParagraph]? {
    guard let root = bundle.resourceURL, !notice.texts.isEmpty else { return nil }
    do {
      let files = try notice.texts.map { path in
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
      }
      return paragraphs(files)
    } catch {
      assertionFailure("\(notice.name) license text is unreadable: \(error)")
      return nil
    }
  }

  public static func paragraphs(_ files: [String]) -> [PutioLicenseParagraph] {
    let parts = files.flatMap { file in
      blocks(file).enumerated().flatMap { index, block in
        parse(block, opensFile: index == 0)
      }
    }
    return parts.enumerated().map { index, part in
      PutioLicenseParagraph(id: index, text: part.text, isHeading: part.isHeading)
    }
  }

  private static func blocks(_ file: String) -> [[String]] {
    var blocks: [[String]] = []
    var current: [String] = []
    for line in file.replacingOccurrences(of: "\r\n", with: "\n").split(
      separator: "\n", omittingEmptySubsequences: false)
    {
      if line.allSatisfy(\.isWhitespace) {
        if !current.isEmpty { blocks.append(current) }
        current = []
      } else {
        current.append(String(line))
      }
    }
    if !current.isEmpty { blocks.append(current) }
    return blocks
  }

  private static func parse(_ block: [String], opensFile: Bool) -> [(text: String, isHeading: Bool)]
  {
    if block.allSatisfy(rule) { return [] }
    if isCentered(block) {
      return block.compactMap { line in rule(line) ? nil : (squeeze(line), true) }
    }
    if opensFile, block.count == 1, isTitle(block[0]) {
      return [(squeeze(block[0]), true)]
    }
    var parts: [(text: String, isHeading: Bool)] = []
    var lines: [String] = []
    func flush() {
      if !lines.isEmpty { parts.append((squeeze(lines.joined(separator: " ")), false)) }
      lines = []
    }
    for (index, line) in block.enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if rule(line) { continue }
      if trimmed.hasPrefix("#") {
        flush()
        parts.append((squeeze(String(trimmed.drop { $0 == "#" })), true))
        continue
      }
      if index + 1 < block.count, rule(block[index + 1]), lines.isEmpty {
        parts.append((squeeze(trimmed), true))
        continue
      }
      if !lines.isEmpty, startsItem(trimmed) { flush() }
      lines.append(trimmed)
    }
    flush()
    return parts
  }

  private static func isCentered(_ block: [String]) -> Bool {
    block.count <= headingBlockLines
      && block.contains { $0.prefix { $0 == " " }.count >= headingIndent }
      && block.allSatisfy { line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count <= headingLength && !startsItem(trimmed)
      }
  }

  private static func isTitle(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.count <= headingLength && !trimmed.hasSuffix(".") && !trimmed.hasSuffix(":")
      && !trimmed.lowercased().hasPrefix("copyright")
  }

  private static func rule(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 3, let mark = trimmed.first, "-=*_".contains(mark) else { return false }
    return trimmed.allSatisfy { $0 == mark }
  }

  private static func startsItem(_ line: String) -> Bool {
    if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { return true }
    let marker = line.prefix { !$0.isWhitespace }
    guard marker.count <= 5, let last = marker.last, last == "." || last == ")" else {
      return false
    }
    let label = marker.dropLast().drop { $0 == "(" }
    return !label.isEmpty
      && (label.allSatisfy(\.isNumber) || (label.count == 1 && label.allSatisfy(\.isLetter)))
  }

  private static func squeeze(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
