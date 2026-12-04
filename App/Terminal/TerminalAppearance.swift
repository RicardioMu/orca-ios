import GhosttyTerminal
import GhosttyTheme
import UIKit

/// The terminal settings iGhostVT ships with: Apple's system palette in each appearance, Ghostty's own
/// face at 10 pt, a blinking block cursor. The view paints no padding so its grid is exact.
@MainActor
enum TerminalAppearance {
  // The official terminal is Tokyo Night in both appearances (theme terminalBg #1a1b26).
  static let lightThemeName = "TokyoNight Night"
  static let darkThemeName = "TokyoNight Night"
  static let defaultFontSize: Float = 10
  static let fontSizeRange: ClosedRange<Float> = 4...64

  static var light: GhosttyThemeDefinition? { GhosttyThemeCatalog.theme(named: lightThemeName) }
  static var dark: GhosttyThemeDefinition? { GhosttyThemeCatalog.theme(named: darkThemeName) }

  /// The desktop's palette as the theme for both appearances; the bundled theme when it sent none.
  static func theme(colors: [String: String]?) -> TerminalTheme {
    guard let colors, colors["background"] != nil else { return theme }
    let configuration = self.configuration(fontSize: fontSize, colors: colors)
    return TerminalTheme(light: configuration, dark: configuration)
  }

  static var theme: TerminalTheme {
    guard let light, let dark else {
      return .default
    }
    return TerminalTheme(light: light.toTerminalConfiguration(), dark: dark.toTerminalConfiguration())
  }

  /// xterm theme keys in ANSI palette order, as the desktop sends them.
  private static let ansiNames = [
    "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
    "brightBlack", "brightRed", "brightGreen", "brightYellow", "brightBlue", "brightMagenta", "brightCyan", "brightWhite",
  ]

  /// `colors` is the desktop's palette; when present it wins over the bundled theme, so both screens match.
  static func configuration(fontSize: Float, colors: [String: String]? = nil) -> TerminalConfiguration {
    TerminalConfiguration { builder in
      builder.withFontSize(fontSize)
      if let colors {
        if let background = colors["background"] { builder.withCustom("background", background) }
        if let foreground = colors["foreground"] { builder.withCustom("foreground", foreground) }
        if let cursor = colors["cursor"] { builder.withCustom("cursor-color", cursor) }
        if let selection = colors["selectionBackground"], selection.count == 7 {
          builder.withCustom("selection-background", selection)
        }
        for (index, name) in ansiNames.enumerated() {
          if let value = colors[name], value.hasPrefix("#") { builder.withCustom("palette", "\(index)=\(value)") }
        }
      }
      builder.withCursorStyleBlink(true)
      builder.withWindowPaddingX(0)
      builder.withWindowPaddingY(0)
      builder.withCustom("window-padding-balance", "false")
      builder.withCustom("window-padding-color", "extend")
    }
  }

  /// The theme's background for an appearance, painted around the terminal so the screen reads as one surface.
  static func background(for traits: UITraitCollection, colors: [String: String]? = nil) -> UIColor {
    if let background = colors?["background"].flatMap(UIColor.init(hex:)) { return background }
    let definition = traits.userInterfaceStyle == .dark ? dark : light
    return definition.flatMap { UIColor(hex: $0.background) } ?? .systemBackground
  }

  /// Pick the system contrast mode from the actual canvas, including custom desktop colors.
  static func interfaceStyle(for background: UIColor) -> UIUserInterfaceStyle {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    guard background.getRed(&red, green: &green, blue: &blue, alpha: nil) else { return .unspecified }
    func linear(_ component: CGFloat) -> CGFloat {
      component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    return luminance < 0.179 ? .dark : .light
  }

  /// One size for pinch and Settings › Terminal: Settings' value once the reader set one there, else the
  /// size pinching last left (or the default).
  static var fontSize: Float {
    get {
      if UserDefaults.standard.object(forKey: "orca.settings.terminalFontSize") != nil {
        return Float(PhoneSettings.terminalFontSize)
      }
      let stored = UserDefaults.standard.float(forKey: "Terminal.fontSize")
      return stored == 0 ? defaultFontSize : min(max(stored, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }
    set {
      UserDefaults.standard.set(newValue, forKey: "Terminal.fontSize")
      // Keep Settings in step once it owns the value; its range is narrower than pinch's.
      if UserDefaults.standard.object(forKey: "orca.settings.terminalFontSize") != nil {
        UserDefaults.standard.set(Double(min(max(newValue.rounded(), 8), 26)), forKey: "orca.settings.terminalFontSize")
      }
    }
  }
}

extension UIColor {
  convenience init?(hex: String) {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
      return nil
    }
    self.init(hex: value)
  }
}
