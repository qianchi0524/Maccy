import Foundation

// Extract only visible text. Clipboard HTML can reference remote resources.
nonisolated enum HTMLTextExtractor {
  static func extract(from data: Data) -> String? {
    guard let html = decode(data) else { return nil }
    var scanner = HTMLScanner(html)
    let text = decodeEntities(scanner.visibleText())
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
  }

  private static func decode(_ data: Data) -> String? {
    if data.starts(with: [0xEF, 0xBB, 0xBF]) {
      return String(data: data.dropFirst(3), encoding: .utf8)
    }
    if data.starts(with: [0xFF, 0xFE]) {
      return String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
    }
    if data.starts(with: [0xFE, 0xFF]) {
      return String(data: data.dropFirst(2), encoding: .utf16BigEndian)
    }

    var prefix = HTMLScanner(String(decoding: data.prefix(2048), as: UTF8.self))
    if let encoding = prefix.declaredEncoding(), let html = String(data: data, encoding: encoding) {
      return html
    }
    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
  }

  private static let namedEntities: [String: Unicode.Scalar] = [
    "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
    "copy": "©", "reg": "®", "trade": "™", "mdash": "—", "ndash": "–", "hellip": "…",
    "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·",
    "times": "×", "divide": "÷", "plusmn": "±", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢"
  ]

  private static func decodeEntities(_ text: String) -> String {
    guard text.utf8.contains(0x26) else { return text }
    var input = text[...].unicodeScalars
    var output = String.UnicodeScalarView()
    while let scalar = input.popFirst() {
      if scalar == "&", let decoded = entity(in: &input) {
        output.append(decoded)
      } else {
        output.append(scalar)
      }
    }
    return String(output)
  }

  private static func entity(in input: inout Substring.UnicodeScalarView) -> Unicode.Scalar? {
    // Stop at the first non-name character so a run of stray ampersands stays linear.
    let name = input.prefix { $0 == "#" || $0.properties.isASCIIHexDigit || isLetter($0) }
    guard input[name.endIndex...].first == ";" else { return nil }
    let value = name.first == "#" ? numericEntity(String(name.dropFirst())) : namedEntities[String(name)]
    if value != nil {
      input = input[input.index(after: name.endIndex)...]
    }
    return value
  }

  private static func numericEntity(_ number: String) -> Unicode.Scalar? {
    let hex = number.hasPrefix("x") || number.hasPrefix("X")
    let digits = number.dropFirst(hex ? 1 : 0)
    guard !digits.isEmpty,
          digits.unicodeScalars.allSatisfy({ hex ? $0.properties.isASCIIHexDigit : ("0"..."9").contains($0) }) else {
      return nil
    }
    guard let code = UInt32(digits, radix: hex ? 16 : 10), code != 0, let scalar = Unicode.Scalar(code) else {
      return "\u{FFFD}"
    }
    if (0x80...0x9F).contains(code) {
      return String(data: Data([UInt8(code)]), encoding: .windowsCP1252)?.unicodeScalars.first ?? scalar
    }
    return scalar
  }
}

private nonisolated func isLetter(_ scalar: Unicode.Scalar) -> Bool {
  ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
}

private nonisolated func isSpace(_ scalar: Unicode.Scalar) -> Bool {
  scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{C}"
}

private nonisolated struct HTMLScanner {
  private typealias Scalars = Substring.UnicodeScalarView

  private nonisolated struct Tag {
    let name: String
    let closing: Bool
    let attributes: Scalars
  }

  private static let blocks: Set<String> = [
    "br", "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6",
    "blockquote", "pre", "section", "article", "header", "footer", "table"
  ]

  private var input: Scalars
  private var output = String.UnicodeScalarView()
  private var separator: Unicode.Scalar?
  private var inHead = false
  private var inPre = false

  init(_ html: String) {
    input = html[...].unicodeScalars
  }

  mutating func visibleText() -> String {
    while let scalar = input.popFirst() {
      if scalar == "<", let tag = readTag() {
        handle(tag)
      } else if !inHead {
        append(scalar)
      }
    }
    return String(output)
  }

  private mutating func append(_ scalar: Unicode.Scalar) {
    if !inPre && isSpace(scalar) {
      separator = separator ?? " "
      return
    }
    if let separator, !output.isEmpty, output.last != "\n" {
      output.append(separator)
    }
    separator = nil
    output.append(scalar)
  }

  private mutating func handle(_ tag: Tag) {
    if tag.name == "head" {
      inHead = !tag.closing
    } else if !inHead {
      if tag.name == "pre" {
        inPre = !tag.closing
      }
      if Self.blocks.contains(tag.name) {
        separator = "\n"
      } else if (tag.name == "td" || tag.name == "th") && separator != "\n" {
        separator = "\t"
      }
    }
  }

  // The opening '<' has already been consumed, even for malformed markup.
  private mutating func readTag() -> Tag? {
    if input.starts(with: "!--".unicodeScalars) {
      skipComment()
      return Tag(name: "", closing: false, attributes: input.prefix(0))
    }
    guard let first = input.first, isLetter(first) || first == "/" || first == "!" || first == "?" else {
      return nil
    }
    let closing = first == "/"
    if closing { input.removeFirst() }
    let name = input.prefix { !isSpace($0) && $0 != "/" && $0 != ">" }
    input = input[name.endIndex...]
    let tag = Tag(name: String(name).lowercased(), closing: closing, attributes: readAttributes())
    if !closing && (tag.name == "script" || tag.name == "style") {
      skipRawText(tag.name)
    }
    return tag
  }

  private mutating func skipComment() {
    input.removeFirst(3)
    while let scalar = input.popFirst() {
      if scalar == "-", input.starts(with: "->".unicodeScalars) {
        input.removeFirst(2)
        return
      }
    }
  }

  private mutating func readAttributes() -> Scalars {
    let attributes = input
    var quote: Unicode.Scalar?
    while let scalar = input.popFirst() {
      if let delimiter = quote {
        if scalar == delimiter { quote = nil }
      } else if scalar == "'" || scalar == "\"" {
        quote = scalar
      } else if scalar == ">" {
        return attributes[..<attributes.index(before: input.startIndex)]
      }
    }
    return input
  }

  private mutating func skipRawText(_ name: String) {
    // JavaScript and CSS may contain literal '<' characters or apparent opening tags.
    while let scalar = input.popFirst() {
      guard scalar == "<", input.first == "/" else { continue }
      let candidate = input.dropFirst().prefix(name.utf8.count)
      guard String(candidate).lowercased() == name,
            let next = input[candidate.endIndex...].first,
            isSpace(next) || next == ">" || next == "/" else { continue }
      input = input[candidate.endIndex...]
      _ = readAttributes()
      return
    }
  }

  mutating func declaredEncoding() -> String.Encoding? {
    while let scalar = input.popFirst() {
      guard scalar == "<", let tag = readTag(), tag.name == "meta", !tag.closing,
            let charset = Self.charset(in: tag.attributes) else { continue }
      let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
      if encoding != kCFStringEncodingInvalidId {
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
      }
    }
    return nil
  }

  private static func charset(in attributes: Scalars) -> String? {
    var remaining = attributes
    var values: [String: String] = [:]
    while let first = remaining.first {
      guard isLetter(first) else {
        remaining.removeFirst()
        continue
      }
      let name = remaining.prefix { !isSpace($0) && $0 != "=" }
      remaining = remaining[name.endIndex...].drop(while: isSpace)
      guard remaining.first == "=" else { continue }
      remaining = remaining.dropFirst().drop(while: isSpace)
      values[String(name).lowercased()] = readValue(from: &remaining).lowercased()
    }
    if let charset = values["charset"] { return charset }
    guard values["http-equiv"] == "content-type", let content = values["content"] else { return nil }
    for parameter in content.split(separator: ";") {
      let pair = parameter.split(separator: "=", maxSplits: 1)
      if pair.count == 2 && pair[0].trimmingCharacters(in: .whitespacesAndNewlines) == "charset" {
        return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n'\""))
      }
    }
    return nil
  }

  private static func readValue(from input: inout Scalars) -> String {
    if let quote = input.first, quote == "'" || quote == "\"" {
      input.removeFirst()
      let value = input.prefix { $0 != quote }
      input = input[value.endIndex...].dropFirst()
      return String(value)
    }
    let value = input.prefix { !isSpace($0) && $0 != "/" }
    input = input[value.endIndex...]
    return String(value)
  }
}
