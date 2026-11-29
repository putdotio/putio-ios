#if os(iOS)
  import CoreGraphics

  enum PutioIOSTypeScale {
    static let body: CGFloat = 17
    static let caption: CGFloat = 13
    static let mono: CGFloat = 13
    static let stateKaomoji: CGFloat = 28
    static let stateTitle: CGFloat = 22
    static let stateMessage: CGFloat = 15
  }

  extension PutioTheme.Typography {
    public static let stateKaomoji = PutioFontRole(
      fontName: mono.fontName, size: PutioIOSTypeScale.stateKaomoji,
      lineHeight: mono.lineHeight, textStyle: .title)
    public static let stateTitle = PutioFontRole(
      fontName: heading.fontName, size: PutioIOSTypeScale.stateTitle,
      lineHeight: heading.lineHeight, textStyle: heading.textStyle)
    public static let stateMessage = PutioFontRole(
      fontName: body.fontName, size: PutioIOSTypeScale.stateMessage,
      lineHeight: body.lineHeight, textStyle: body.textStyle)
  }
#endif
