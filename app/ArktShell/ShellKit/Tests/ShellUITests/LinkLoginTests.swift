import Foundation
import Testing
@testable import ShellUI

/// `URL.withoutLogin` (#1172): a copied or shared link carries no name and password, and is otherwise the same text.
struct LinkLoginTests {
  @Test(arguments: [
    ("https://user:pass@example.com/a?b=c#d", "https://example.com/a?b=c#d"),
    ("https://user@example.com/", "https://example.com/"),
    ("https://user:@example.com", "https://example.com"),
    ("https://:pass@example.com/", "https://example.com/"),
    ("https://@example.com/", "https://example.com/"),
    ("https://us%40er:p%3Aa%2Fss@example.com/", "https://example.com/"),
    ("HTTPS://user:pass@EXAMPLE.com:8443/A", "HTTPS://EXAMPLE.com:8443/A"),
    ("http://user:pass@[2001:db8::1]:8080/x", "http://[2001:db8::1]:8080/x"),
    ("https://user:pass@example.com?next=a@b", "https://example.com?next=a@b"),
    ("https://user:pass@example.com#a@b", "https://example.com#a@b"),
    ("https://user:pass@example.com/@me?q=1%2B1+2%2F3&e=#", "https://example.com/@me?q=1%2B1+2%2F3&e=#"),
    ("ftp://user:pass@example.com/file", "ftp://example.com/file"),
    ("view-source:https://user:pass@example.com/a", "view-source:https://example.com/a"),
  ])
  func aNameAndPasswordAreLeftOut(link: String, expected: String) throws {
    let url = try #require(URL(string: link))
    #expect(url.withoutLogin.absoluteString == expected)
  }

  @Test(arguments: [
    "https://example.com/@user/post", "https://example.com/?mail=a@example.org", "https://example.com/#a:b@c",
    "https://example.com?to=x:y@example.org", "https://example.com/a?u=https://user:pass@example.org/",
    "https://example.com/?q=%2B%2F+a&empty=&flag", "https://example.com:8443/a%20b?#", "http://[2001:db8::1]:8080/",
    "mailto:a@example.com?body=https://b@example.org/", "about:blank", "file:///tmp/a@b.html", "data:text/plain,a://b@c",
  ])
  func anyOtherLinkIsUnchanged(link: String) throws {
    let url = try #require(URL(string: link))
    #expect(url.withoutLogin.absoluteString == link)
  }
}
