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

  /// Most of a line's box is its backdrop. Require repeated ink over at least 2.5%
  /// of the box so an isolated pixel cannot qualify low-contrast antialiasing.
  static func sample(_ luminances: [Double]) -> Sample? {
    guard luminances.count >= 32 else { return nil }
    let sorted = luminances.sorted()
    let background = sorted[sorted.count / 2]
    let margin = max(8, sorted.count / 40) - 1
    let darkInk = sorted[margin]
    let lightInk = sorted[sorted.count - 1 - margin]
    let ratio = max((background + 0.05) / (darkInk + 0.05), (lightInk + 0.05) / (background + 0.05))
    return Sample(background: background, ratio: ratio)
  }
}
