import Foundation

extension URL {
  /// The address without the user name and password in it (`https://name:password@example.com/`, also behind
  /// `view-source:`): what is written to disk (#612), copied or shared (#1172). Every other character stays as it was.
  /// Opening a page keeps them. Nil when the rest is no address; none is known.
  public var withoutUserAndPassword: URL? {
    let text = absoluteString
    guard text.utf8.contains(UInt8(ascii: "@")) else { return self }     // most have none, and this is quick to see
    // Only a scheme may come before the "//": in `mailto:` or `about:` a later one is not an address of its own.
    guard let slashes = text.firstRange(of: "://"),
      text[..<slashes.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || "+-.:".contains($0) })
    else { return self }
    let authority = text[slashes.upperBound...].prefix { !"/?#".contains($0) }
    guard let at = authority.lastIndex(of: "@") else { return self }
    guard let clean = URL(string: "\(text[..<slashes.upperBound])\(text[text.index(after: at)...])"),
      clean.user == nil, clean.password == nil
    else { return nil }
    return clean
  }

  /// What is written for a row or a page that must be there: an empty page when the address cannot be cleaned.
  public var storedAddress: URL { withoutUserAndPassword ?? URL(string: "about:blank")! }
}
