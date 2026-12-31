import AppKit
import Testing
import Defaults
@testable import Maccy

private final class BundleToken {}

private func textImage(_ text: String) -> NSImage {
  let string = NSAttributedString(string: text, attributes: [
    .font: NSFont.boldSystemFont(ofSize: 48),
    .foregroundColor: NSColor.black
  ])
  let size = NSSize(width: string.size().width + 40, height: string.size().height + 40)
  return NSImage(size: size, flipped: false) { rect in
    NSColor.white.setFill()
    rect.fill()
    string.draw(at: NSPoint(x: 20, y: 20))
    return true
  }
}

private let stringTitleCases: [(input: String, title: String)] = [
  ("foo", "foo"),
  ("   foo bar   ", "···foo bar···"),
  ("\nfoo\nbar\n", "⏎foo⏎bar⏎"),
  ("\tfoo\tbar\t", "⇥foo⇥bar⇥")
]

private let htmlTextCases: [(html: String, expected: String?)] = [
  ("before <img src='https://example.invalid/photo.jpg'> after", "before after"),
  ("<img src='https://example.invalid/photo.jpg' alt='ignored'>", nil),
  ("<HEAD><title>Hidden</title><link href='https://example.invalid'></HEAD>shown", "shown"),
  ("a<!-- hidden > --><ScRiPt>if (a < b) run()</script><style>url(hidden)</STYLE>b", "ab"),
  ("<div> &nbsp; </div>", nil),
  ("&amp; &#123; &#x1F600; &lt;b&gt; &unknown; &amp;lt;", "& { \u{1F600} <b> &unknown; &lt;"),
  ("&copy;&nbsp;&mdash;&hellip;&euro;&#128;", "©\u{A0}—…€€"),
  ("&#0;&#xD800;&#1114112;&#999999999999;", String(repeating: "\u{FFFD}", count: 4)),
  ("<div>one<br><br/>two</div> \n<p>three</p><div>four</div>", "one\ntwo\nthree\nfour"),
  ("<table><tr><th>A</th><td>B</td></tr><tr><td>C</td></tr></table>", "A\tB\nC"),
  ("  one \t \r\n two   <pre>  three\n\tfour  </pre>five ", "one two\n  three\n\tfour  \nfive"),
  ("<a title=\"x > y\">foo</a>", "foo"),
  ("a < b", "a < b"),
  ("before <a title='unfinished>", "before"),
  ("<div>open <b>text", "open text"),
  ("before<!-- no end", "before"),
  ("before<script>if (a < b)", "before"),
  ("<style>unclosed", nil),
  ("<head>unclosed", nil)
]

private let objectReplacementTitleCases: [(input: String, title: String)] = [
  ("\u{FFFC}foo\u{FFFC}bar\u{FFFC}", "foobar"),
  ("\u{FFFC}\u{FFFC}", "")
]

private let zeroWidthNonJoinerTitleCases: [(input: String, title: String)] = [
  ("\u{200C}中\u{200C}\u{200C}", "中"),
  ("\u{200C}\u{200C}", "")
]

extension SharedStateTests {
  @MainActor
  struct HistoryItemTests {
    @Test("Sorted pins place letters before symbols")
    func sortedPinsPlacesLettersBeforeSymbols() {
      #expect(
        HistoryItem.sortedPins(["/", "c", "[", "b", "-", "\\", "y"]) ==
        ["b", "c", "y", "-", "/", "[", "\\"]
      )
    }

    @Test("Title for string", arguments: stringTitleCases)
    func titleForString(input: String, title: String) {
      #expect(historyItem(input).title == title)
    }

    // U+FFFC arrives from rich text with inline attachments and hangs CoreText
    // on macOS 26. See https://github.com/p0deje/Maccy/issues/1520.
    @Test("Title without object replacement characters", arguments: objectReplacementTitleCases)
    func titleWithObjectReplacementCharacters(input: String, title: String) {
      #expect(historyItem(input).title == title)
    }

    // U+200C wraps CJK text copied from web pages and hangs CoreText the same
    // way. See https://github.com/p0deje/Maccy/issues/1658.
    @Test("Title without zero width non-joiners", arguments: zeroWidthNonJoinerTitleCases)
    func titleWithZeroWidthNonJoiners(input: String, title: String) {
      #expect(historyItem(input).title == title)
    }

    @Test("Title for RTF")
    func titleWithRTF() {
      let rtf = NSAttributedString(string: "foo").rtf(
        from: NSRange(0...2),
        documentAttributes: [:]
      )
      #expect(historyItem(rtf, .rtf).title == "foo")
    }

    @Test("Title for HTML")
    func titleWithHTML() {
      let html = "<a href='#'>foo</a>".data(using: .utf8)
      #expect(historyItem(html, .html).title == "foo")
    }

    @Test("HTML previews preserve the original bytes", arguments: htmlTextCases)
    func htmlPreview(html: String, expected: String?) {
      let data = Data(html.utf8)
      let item = historyItem(data, .html)
      #expect(item.htmlText == expected)
      #expect(item.previewableText == (expected ?? ""))
      #expect(item.htmlData == data)
    }

    @Test("HTML byte order marks take precedence over meta charset")
    func htmlByteOrderMarks() throws {
      let html = "<meta charset=windows-1252><p>café</p>"
      let encodings: [(String.Encoding, [UInt8])] = [
        (.utf8, [0xEF, 0xBB, 0xBF]), (.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF])
      ]
      for (encoding, prefix) in encodings {
        let data = try #require(html.data(using: encoding))
        #expect(HTMLTextExtractor.extract(from: Data(prefix) + data) == "café")
      }
    }

    @Test("HTML charset declarations override valid UTF-8", arguments: [
      "<meta charset=\"windows-1252\">",
      "<META CHARSET=windows-1252>",
      "<meta content='text/html; charset=windows-1252' HTTP-EQUIV=Content-Type>"
    ])
    func htmlDeclaredCharset(meta: String) {
      let data = Data(meta.utf8) + Data([0xC2, 0xA3])
      #expect(HTMLTextExtractor.extract(from: data) == "Â£")
    }

    @Test("HTML falls back to Windows-1252 for invalid UTF-8")
    func htmlFallbackCharset() {
      #expect(HTMLTextExtractor.extract(from: Data([0x80])) == "€")
    }

    @Test("Plain text and RTF take precedence over HTML")
    func htmlPreviewPrecedence() throws {
      let item = historyItem(Data("<p>HTML</p>".utf8), .html)
      let rich = NSAttributedString(string: "rich")
      let data = try #require(rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
      item.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.rtf.rawValue, value: data))
      #expect(item.previewableText == "rich")
      let plain = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("plain".utf8))
      item.contents.append(plain)
      #expect(item.previewableText == "plain")
      let url = URL(fileURLWithPath: "/tmp/file.txt")
      item.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.fileURL.rawValue,
                                              value: url.dataRepresentation))
      #expect(item.previewableText == url.absoluteString)
    }

    @Test("Image bytes alone suppress HTML fallback even when the image cannot decode")
    func htmlWithImage() {
      let item = historyItem(Data("<b>HTML</b>".utf8), .html)
      item.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Data([0])))
      item.title = "recognized"
      #expect(item.previewableText == "recognized")
    }

    @Test("Image has an empty title")
    func image() throws {
      let image = try #require(NSImage(named: "NSBluetoothTemplate"))
      #expect(historyItem(image).title == "")
    }

    @Test("Image skips automatic OCR when disabled")
    func imageSkipsAutomaticOCRWhenDisabled() async throws {
      let original = Defaults[.recognizeImageText]
      Defaults[.recognizeImageText] = false
      defer { Defaults[.recognizeImageText] = original }
      let item = historyItem(textImage("Hello Maccy"))
      try await Task.sleep(for: .milliseconds(300))
      #expect(item.title == "")
    }

    @Test("Image title becomes the recognized text")
    func imageTitleBecomesRecognizedText() async throws {
      let original = Defaults[.recognizeImageText]
      Defaults[.recognizeImageText] = true
      defer { Defaults[.recognizeImageText] = original }
      let item = historyItem(textImage("Hello Maccy"))
      let deadline = ContinuousClock.now + .seconds(10)
      while item.title.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
      }
      #expect(item.title == "Hello Maccy")
    }

    @Test("Title for file", arguments: ["/tmp/foo.bar", "/tmp/产品培训/产品培训.txt"])
    func file(path: String) {
      let url = URL(fileURLWithPath: path)
      #expect(historyItem(url).title == "file://\(path)")
    }

    @Test("Text from Universal Clipboard")
    func textFromUniversalClipboard() {
      let url = URL(fileURLWithPath: "/tmp/foo.bar")
      let fileURLContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: url.dataRepresentation
      )
      let textContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: url.lastPathComponent.data(using: .utf8)
      )
      let universalClipboardContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
        value: "".data(using: .utf8)
      )
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [fileURLContent, textContent, universalClipboardContent]
      item.title = item.generateTitle()
      #expect(item.title == "foo.bar")
    }

    @Test("Image from Universal Clipboard")
    func imageFromUniversalClipboard() throws {
      let url = try #require(Bundle(for: BundleToken.self).url(forResource: "guy", withExtension: "jpeg"))
      let fileURLContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: url.dataRepresentation
      )
      let universalClipboardContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
        value: "".data(using: .utf8)
      )
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [fileURLContent, universalClipboardContent]
      let image = try #require(item.image)
      let expected = try #require(NSImage(data: try Data(contentsOf: url)))
      #expect(image.tiffRepresentation == expected.tiffRepresentation)
    }

    @Test("File from Universal Clipboard")
    func fileFromUniversalClipboard() {
      let url = URL(fileURLWithPath: "/tmp/foo.bar")
      let fileURLContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: url.dataRepresentation
      )
      let universalClipboardContent = HistoryItemContent(
        type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
        value: "".data(using: .utf8)
      )
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [fileURLContent, universalClipboardContent]
      item.title = item.generateTitle()
      #expect(item.title == "file:///tmp/foo.bar")
    }

    @Test("Item without data has an empty title")
    func itemWithoutData() {
      #expect(historyItem(nil).title == "")
    }

    @Test("Several items can have an empty pin")
    func severalItemsCanHaveEmptyPin() {
      let item1 = historyItem("foo")
      item1.pin = ""
      let item2 = historyItem("bar")
      item2.pin = ""
      #expect(throws: Never.self) {
        try Storage.shared.context.save()
      }
      #expect(item1.pin == "")
      #expect(item2.pin == "")
    }

    private func historyItem(_ value: String?) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value?.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }

    private func historyItem(_ data: Data?, _ type: NSPasteboard.PasteboardType) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: type.rawValue,
          value: data
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }

    private func historyItem(_ value: NSImage) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.tiff.rawValue,
          value: value.tiffRepresentation
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }

    private func historyItem(_ value: URL) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.fileURL.rawValue,
          value: value.dataRepresentation
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value.lastPathComponent.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()

      return item
    }
  }
}
