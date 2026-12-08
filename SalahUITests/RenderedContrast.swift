import AppKit
import SalahUI
import XCTest

/// Samples a fully visible, single text element in the same screenshot used for the
/// audit. Both the top-left accessibility frame and the image stay in the window's
/// coordinate system, independent of the display's backing scale.
@MainActor
struct RenderedContrast {
  let screenshot: XCUIScreenshot
  private let image: CGImage
  private let frame: CGRect

  init?(_ window: XCUIElement) {
    frame = window.frame
    screenshot = window.screenshot()
    guard !frame.isEmpty,
      let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { return nil }
    self.image = image
  }

  struct Sample {
    let background: Double
    let ratio: Double
  }

  func sample(in textFrame: CGRect) -> Sample? {
    guard !textFrame.isEmpty, frame.contains(textFrame) else { return nil }
    let scaleX = CGFloat(image.width) / frame.width
    let scaleY = CGFloat(image.height) / frame.height
    let rect = CGRect(
      x: (textFrame.minX - frame.minX) * scaleX, y: (textFrame.minY - frame.minY) * scaleY,
      width: textFrame.width * scaleX, height: textFrame.height * scaleY)
    guard let crop = image.cropping(to: rect.integral),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
        bytesPerRow: crop.width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let data = context.data
    else { return nil }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    var luminances: [Double] = []
    for index in 0..<(crop.width * crop.height) {
      let pixel = pixels.advanced(by: index * 4)
      guard pixel[3] == 255 else { return nil }
      let color = ThemeColor(
        red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255,
        blue: Double(pixel[2]) / 255)
      luminances.append(color.relativeLuminance)
    }
    return Self.sample(luminances)
  }

  /// Most pixels in a single line show its backdrop. Sample the core of its strokes
  /// only when they cover both 2.5% of the crop and a quarter of the visible ink.
  static func sample(_ luminances: [Double]) -> Sample? {
    guard luminances.count >= 32 else { return nil }
    let background = luminances.sorted()[luminances.count / 2]
    let ink = luminances.map {
      (max($0, background) + 0.05) / (min($0, background) + 0.05)
    }.filter { $0 >= 1.15 }.sorted(by: >)
    let required = max(8, (luminances.count + 39) / 40, (ink.count + 3) / 4)
    guard ink.count >= required else { return nil }
    return Sample(background: background, ratio: ink[required - 1])
  }

  /// The hero's time and footer, and schedule labels whose frames have no badge or
  /// icon over them. A current row can cover the end of its name or detail with Now.
  static func canMeasure(_ id: String) -> Bool {
    if id == "menu.hero.time" || id == "menu.hero.footer" { return true }
    let parts = id.split(separator: ".")
    guard parts.count == 5, parts[0] == "menu", parts[1] == "row" else { return false }
    return parts[4] == "time"
      || (parts[3] != "current" && (parts[4] == "name" || parts[4] == "detail"))
  }
}
