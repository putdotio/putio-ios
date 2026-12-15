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

func addScenery(to stack: URL) throws {
  let middle = "Scenery.imagestacklayer"
  try files.copyItem(
    at: stack.appendingPathComponent("Front.imagestacklayer"),
    to: stack.appendingPathComponent(middle))
  let contents = """
    {"info":{"author":"xcode","version":1},"layers":[
      {"filename":"Front.imagestacklayer"},
      {"filename":"\(middle)"},
      {"filename":"Back.imagestacklayer"}]}
    """
  try contents.write(
    to: stack.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}

func television(at catalog: URL, blueprint: Bool) throws {
  let tile = try image(blueprint ? "blueprint-grid.png" : "nightly-starfield.png")
  let logo = try image("logo-retro-dark.svg")
  let moon = try image("nightly-fullmoon.png")
  let saucer = try image("nightly-saucer.png")
  if !blueprint {
    for path in try files.subpathsOfDirectory(atPath: catalog.path)
    where path.hasSuffix(".imagestack") {
      try addScenery(to: catalog.appendingPathComponent(path))
    }
  }
  for path in try files.subpathsOfDirectory(atPath: catalog.path) where path.hasSuffix(".png") {
    let url = catalog.appendingPathComponent(path)
    let front = path.contains("/Front.imagestacklayer/")
    let back = path.contains("/Back.imagestacklayer/")
    let scenery = path.contains("/Scenery.imagestacklayer/")
    let shelf = !front && !back && !scenery
    let original = try NSBitmapImageRep(data: Data(contentsOf: url))
    guard let original else { throw CocoaError(.fileReadCorruptFile) }
    let size = NSSize(width: original.pixelsWide, height: original.pixelsHigh)
    try render(url, size: size, alpha: front || scenery) { rect in
      let h = rect.height
      let width = shelf ? h * 8 / 3 : rect.width
      let inset = (rect.width - width) / 2
      if back || shelf {
        let color =
          blueprint
          ? NSColor(srgbRed: 25 / 255, green: 121 / 255, blue: 230 / 255, alpha: 1)
          : NSColor(white: 5 / 255, alpha: 1)
        color.setFill()
        rect.fill()
        let step = h * (blueprint ? 0.08 : 0.8)
        let origin = !blueprint && inset > 0 ? inset - step : 0
        for x in stride(from: origin, to: rect.width, by: step) {
          for y in stride(from: CGFloat.zero, to: h, by: step) {
            tile.draw(in: NSRect(x: x, y: y, width: step, height: step))
          }
        }
      }
      if !blueprint && (scenery || shelf) {
        let diameter = h * (shelf ? 0.28 : 0.22)
        let moonX = max(width * 0.13 - diameter / 2, width * 0.08)
        moon.draw(
          in: NSRect(
            x: inset + moonX, y: h * (shelf ? 0.05 : 0.1), width: diameter, height: diameter))
        let shipWidth = width * 0.2
        let shipHeight = shipWidth * saucer.size.height / saucer.size.width
        saucer.draw(
          in: NSRect(
            x: inset + width * (shelf ? 0.75 : 0.72),
            y: h * 0.8 - shipHeight / 2, width: shipWidth, height: shipHeight))
      }
      if front || shelf {
        let logoWidth = blueprint ? h * (shelf ? 1.1 : 0.96) : width * (shelf ? 0.52 : 0.6875)
        let height = logoWidth * 112 / 376
        let frame = NSRect(
          x: rect.midX - logoWidth / 2, y: rect.midY - height / 2, width: logoWidth, height: height)
        NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        logo.draw(in: frame)
        if blueprint {
          NSColor.white.setFill()
          frame.fill(using: .sourceIn)
        }
        NSGraphicsContext.current?.cgContext.endTransparencyLayer()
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
