import SwiftUI

/// Both documents travel with the watch so they can be read before iPhone setup or offline.
struct WatchLegalLinks: View {
  let copy: WatchCopy

  var body: some View {
    document(
      title: copy("Privacy Policy", "سياسة الخصوصية"), resource: "privacy", extension: "md",
      url: AppResources.privacyPolicyURL
    )
    .accessibilityIdentifier("legal.privacy")
    document(
      title: copy("Audio licenses", "تراخيص التسجيلات الصوتية"), resource: "NOTICE", extension: nil,
      url: URL(string: "https://github.com/salah-kit/Salah/blob/main/NOTICE")!
    )
    .accessibilityIdentifier("legal.audio")
  }

  private func document(title: String, resource: String, extension fileExtension: String?, url: URL)
    -> some View
  {
    NavigationLink {
      WatchLegalDocument(title: title, resource: resource, fileExtension: fileExtension, url: url)
    } label: {
      Text(verbatim: title)
    }
  }
}

struct WatchLegalDocument: View {
  let title: String
  let resource: String
  let fileExtension: String?
  let url: URL
  @Environment(WatchAppRuntime.self) private var runtime
  @Environment(\.dismiss) private var dismiss
  @State private var paragraphs: [String] = []

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Link(destination: url) {
          Label(title, systemImage: "safari")
        }
        ForEach(paragraphs.indices, id: \.self) { index in
          let paragraph = paragraphs[index]
          if paragraph.hasPrefix("#") {
            Text(verbatim: String(paragraph.drop(while: { $0 == "#" || $0 == " " })))
              .font(.headline)
              .accessibilityAddTraits(.isHeader)
          } else if fileExtension == "md" {
            Text(
              (try? AttributedString(markdown: paragraph))
                ?? AttributedString(paragraph))
          } else {
            Text(verbatim: paragraph)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, WatchMetrics.screenInset)
    }
    .navigationTitle(Text(verbatim: title))
    .onChange(of: runtime.audio.isPlaying) { _, playing in
      if playing { dismiss() }
    }
    .task {
      guard let file = Bundle.main.url(forResource: resource, withExtension: fileExtension),
        let contents = try? String(contentsOf: file, encoding: .utf8)
      else { return }
      paragraphs = Self.paragraphs(in: contents, markdown: fileExtension == "md")
    }
  }

  /// SwiftUI Text renders inline Markdown. Give each list item its own view and VoiceOver stop.
  static func paragraphs(in source: String, markdown: Bool) -> [String] {
    source.components(separatedBy: "\n\n").filter { !$0.isEmpty }.flatMap { paragraph -> [String] in
      guard markdown, paragraph.hasPrefix("- ") else { return [paragraph] }
      return String(paragraph.dropFirst(2)).components(separatedBy: "\n- ").map { "• " + $0 }
    }
  }
}
