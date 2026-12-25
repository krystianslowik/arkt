import Foundation

extension URL {
  /// The link without the name and password some addresses carry (`https://user:pass@host/`), for everything that
  /// hands a link on: a copy or a share must not give a password away (#1172). Every other character stays as it was.
  /// Opening a page keeps them.
  var withoutLogin: URL {
    let text = absoluteString
    // Only a scheme may come before the "//": in `mailto:` or `about:` a later one is not an address of its own.
    guard let slashes = text.firstRange(of: "://"),
          text[..<slashes.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || "+-.:".contains($0) }) else { return self }
    let authority = text[slashes.upperBound...].prefix { !"/?#".contains($0) }
    guard let at = authority.lastIndex(of: "@") else { return self }
    // No address is known whose shortened text is not a URL.
    return URL(string: "\(text[..<slashes.upperBound])\(text[text.index(after: at)...])") ?? self
  }
}
