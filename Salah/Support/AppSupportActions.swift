import AppKit
import SwiftUI

enum AppSupportActions {
  static let supportURL = URL(string: "https://salah-kit.github.io/Salah/support/")!
  static let privacyPolicyURL = URL(string: "https://salah-kit.github.io/Salah/privacy/")!

  static func openHelp() {
    NSWorkspace.shared.open(supportURL)
  }

  static func openAboutPanel() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(options: aboutPanelOptions)
  }

  private static var aboutPanelOptions: [NSApplication.AboutPanelOptionKey: Any] {
    [
      .credits: aboutCredits()
    ]
  }

  static func aboutCredits(locale: Locale = .app) -> NSAttributedString {
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.alignment = .center
    paragraphStyle.baseWritingDirection =
      locale.preferredLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight

    let regular: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 12),
      .paragraphStyle: paragraphStyle,
    ]
    let bold: [NSAttributedString.Key: Any] = [
      .font: NSFont.boldSystemFont(ofSize: 12),
      .paragraphStyle: paragraphStyle,
    ]
    let link: [NSAttributedString.Key: Any] = regular.merging([
      .foregroundColor: NSColor.linkColor
    ]) { _, new in new }

    func linked(_ string: String, url: String) -> NSAttributedString {
      var attributes = link
      attributes[.link] = URL(string: url)
      return NSAttributedString(string: string, attributes: attributes)
    }

    let credits = NSMutableAttributedString()
    func append(_ string: String, attributes: [NSAttributedString.Key: Any]) {
      credits.append(NSAttributedString(string: string, attributes: attributes))
    }

    append(
      "\n\(localizedString("about.credits.development", locale: locale)):\n",
      attributes: bold
    )
    credits.append(
      linked("The Salah Kit Authors\n\n\n", url: "https://github.com/salah-kit/Salah"))
    append(
      "\(localizedString("about.credits.calculationSource", locale: locale))\n",
      attributes: regular
    )
    credits.append(
      linked("github.com/salah-kit/SalahTimes\n\n", url: "https://github.com/salah-kit/SalahTimes"))
    credits.append(
      linked(
        localizedString("about.credits.support", locale: locale),
        url: supportURL.absoluteString))
    append(" · ", attributes: regular)
    credits.append(
      linked(
        "\(localizedString("about.credits.privacyPolicy", locale: locale))\n\n",
        url: privacyPolicyURL.absoluteString))
    append(
      "\(localizedString("about.credits.audioLicenses", locale: locale)):\n",
      attributes: bold
    )
    if let noticeURL = AppResources.bundle.url(forResource: "NOTICE", withExtension: nil),
      let noticeText = try? String(contentsOf: noticeURL, encoding: .utf8)
    {
      let noticeStyle = NSMutableParagraphStyle()
      noticeStyle.alignment = .left
      noticeStyle.baseWritingDirection = .leftToRight
      let noticeAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 10),
        .foregroundColor: NSColor.secondaryLabelColor,
        .paragraphStyle: noticeStyle,
      ]
      append(
        "\n\(noticeText.trimmingCharacters(in: .whitespacesAndNewlines))\n",
        attributes: noticeAttributes)
    } else {
      append("Adhan recordings by Ahmed Khalaf, copyright 2026 (", attributes: regular)
      credits.append(linked("CC BY 4.0", url: "https://creativecommons.org/licenses/by/4.0/"))
      append(" · ", attributes: regular)
      credits.append(linked("Athan", url: "https://github.com/nandxorandor/Athan"))
      append(")\n", attributes: regular)
    }
    return credits
  }
}
