import AppKit

let files = FileManager.default
let reference = CommandLine.arguments.count == 4
let output = URL(fileURLWithPath: reference ? CommandLine.arguments[1] : "build/Artwork")
let sources = URL(fileURLWithPath: "node_modules/@putdotio/design/system/assets")

func image(_ name: String) throws -> NSImage {
  guard let result = NSImage(contentsOf: sources.appendingPathComponent(name)) else {
    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: name])
  }
  return result
}

func render(_ url: URL, size: NSSize, alpha: Bool = false, draw: (NSRect) -> Void) throws {
  guard
    let space = CGColorSpace(name: CGColorSpace.sRGB),
    let bitmap = CGContext(
      data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
      bytesPerRow: 0, space: space,
      bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)
  else { throw CocoaError(.fileWriteUnknown) }
  let context = NSGraphicsContext(cgContext: bitmap, flipped: false)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  context.imageInterpolation = .high
  draw(NSRect(origin: .zero, size: size))
  NSGraphicsContext.restoreGraphicsState()
  guard let result = bitmap.makeImage(),
    let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
  else {
    throw CocoaError(.fileWriteUnknown)
  }
  try data.write(to: url, options: .atomic)
}

func square(_ icon: NSImage, at catalog: URL, platform: String) throws {
  let set = catalog.appendingPathComponent("AppIcon.appiconset")
  try files.createDirectory(at: set, withIntermediateDirectories: true)
  let contents = """
    {"images":[{"filename":"icon.png","idiom":"universal","platform":"\(platform)","size":"1024x1024"}],
     "info":{"author":"xcode","version":1}}
    """
  try contents.write(
    to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
  try render(set.appendingPathComponent("icon.png"), size: NSSize(width: 1024, height: 1024)) {
    icon.draw(in: $0)
  }
}

func moonrise(at catalog: URL, name: String) throws {
  let rgb =
    name == "Blueprint" ? [25, 120, 230] : Array(repeating: name == "Starfield" ? 5 : 51, count: 3)
  let set = catalog.appendingPathComponent("MoonriseBackground.colorset")
  try files.createDirectory(at: set, withIntermediateDirectories: true)
  let values = rgb.map { String(format: "0x%02X", $0) }
  let colors = """
    {"colors":[{"idiom":"universal","color":{"color-space":"srgb","components":{
      "red":"\(values[0])","green":"\(values[1])","blue":"\(values[2])","alpha":"1.000"}}}],
      "info":{"author":"xcode","version":1}}
    """
  try colors.write(
    to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
  var images = ["MoonriseLogo": "logo-retro-dark.svg"]
  if name == "Starfield" {
    images["MoonriseMoon"] = "nightly-fullmoon.png"
    images["MoonriseShip"] = "nightly-saucer.png"
    images["MoonriseStars"] = "nightly-starfield.png"
  }
  for (key, source) in images {
    let folder = catalog.appendingPathComponent("\(key).imageset")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    try files.copyItem(
      at: sources.appendingPathComponent(source), to: folder.appendingPathComponent(source))
    let properties =
      source.hasSuffix(".svg") ? #","properties":{"preserves-vector-representation":true}"# : ""
    let contents = """
      {"images":[{"idiom":"universal","filename":"\(source)"}],"info":{"author":"xcode","version":1}\(properties)}
      """
    try contents.write(
      to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
  }
}

func television(at catalog: URL, blueprint: Bool) throws {
  let tile = try image(blueprint ? "blueprint-grid.png" : "nightly-starfield.png")
  let logo = try image("logo-retro-dark.svg")
  let moon = try image("nightly-fullmoon.png")
  let saucer = try image("nightly-saucer.png")
  for path in try files.subpathsOfDirectory(atPath: catalog.path) where path.hasSuffix(".png") {
    let url = catalog.appendingPathComponent(path)
    let front = url.lastPathComponent.hasPrefix("front")
    let back = url.lastPathComponent.hasPrefix("back")
    let shelf = !front && !back
    let original = try NSBitmapImageRep(data: Data(contentsOf: url))
    guard let original else { throw CocoaError(.fileReadCorruptFile) }
    let size = NSSize(width: original.pixelsWide, height: original.pixelsHigh)
    try render(url, size: size, alpha: front) { rect in
      let h = rect.height
      if !front {
        let color =
          blueprint
          ? NSColor(srgbRed: 25 / 255, green: 121 / 255, blue: 230 / 255, alpha: 1)
          : NSColor(white: 5 / 255, alpha: 1)
        color.setFill()
        rect.fill()
        let step = h * (blueprint ? 0.08 : 0.8)
        for x in stride(from: CGFloat.zero, to: rect.width, by: step) {
          for y in stride(from: CGFloat.zero, to: h, by: step) {
            tile.draw(in: NSRect(x: x, y: y, width: step, height: step))
          }
        }
        if !blueprint {
          moon.draw(
            in: NSRect(x: rect.midX - h * 0.61, y: h * 0.69, width: h * 0.18, height: h * 0.18))
        }
      }
      if !back {
        let width = h * (shelf ? 1.1 : 0.96)
        let height = width * 112 / 376
        let frame = NSRect(
          x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        logo.draw(in: frame)
        if blueprint {
          NSColor.white.setFill()
          frame.fill(using: .sourceIn)
        }
        NSGraphicsContext.current?.cgContext.endTransparencyLayer()
        if !blueprint {
          saucer.draw(
            in: NSRect(x: rect.midX + h * 0.23, y: h * 0.12, width: h * 0.32, height: h * 0.1475))
        }
      }
    }
  }
}

if !reference && files.fileExists(atPath: output.path) { try files.removeItem(at: output) }
for (name, source) in [
  ("Blueprint", "dev-blueprint"), ("Starfield", "nightly-starfield"), ("Charcoal", "prod-dark"),
] {
  if reference && name != CommandLine.arguments[2] { continue }
  let icon = try image("app-icon-\(source).png")
  for platform in ["iOS", "watchOS", "tvOS"] {
    if reference && platform != CommandLine.arguments[3] { continue }
    let catalog = output.appendingPathComponent("\(platform)/\(name).xcassets")
    try files.createDirectory(
      at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
    if platform == "tvOS" {
      try files.copyItem(atPath: "Apps/tvOS/Resources/Assets.xcassets", toPath: catalog.path)
      if name != "Charcoal" { try television(at: catalog, blueprint: name == "Blueprint") }
    } else {
      try square(icon, at: catalog, platform: platform.lowercased())
    }
    if platform != "watchOS" { try moonrise(at: catalog, name: name) }
  }
}
