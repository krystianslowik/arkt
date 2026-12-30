import Foundation
import MemoryDefaults
import Testing

/// The tests' in-memory defaults answer as a suite does, and nothing reaches the real defaults.
struct MemoryDefaultsTests {
  @Test func everyTypeComesBackAndNothingReachesTheRealDefaults() throws {
    let defaults = MemoryDefaults(), url = try #require(URL(string: "https://page.test/a"))
    defaults.set(true, forKey: "memoryDefaults.bool")
    defaults.set(3, forKey: "memoryDefaults.int")
    defaults.set(2.5, forKey: "memoryDefaults.double")
    defaults.set(Float(1.5), forKey: "memoryDefaults.float")
    defaults.set(url, forKey: "memoryDefaults.url")
    defaults.set("text", forKey: "memoryDefaults.string")
    defaults.set(["a", "b"], forKey: "memoryDefaults.list")
    defaults.set(["a": 1], forKey: "memoryDefaults.dictionary")
    defaults.set(Data([1, 2]), forKey: "memoryDefaults.data")

    #expect(defaults.bool(forKey: "memoryDefaults.bool"))
    #expect(defaults.object(forKey: "memoryDefaults.bool") as? Bool == true)
    #expect(defaults.integer(forKey: "memoryDefaults.int") == 3)
    #expect(defaults.double(forKey: "memoryDefaults.double") == 2.5)
    #expect(defaults.float(forKey: "memoryDefaults.float") == 1.5)
    #expect(defaults.url(forKey: "memoryDefaults.url") == url)
    #expect(defaults.string(forKey: "memoryDefaults.string") == "text")
    #expect(defaults.stringArray(forKey: "memoryDefaults.list") == ["a", "b"])
    #expect(defaults.dictionary(forKey: "memoryDefaults.dictionary") as? [String: Int] == ["a": 1])
    #expect(defaults.data(forKey: "memoryDefaults.data") == Data([1, 2]))
    #expect(defaults.stored.count == 9, "every writer lands in memory")
    for key in defaults.stored.keys { #expect(UserDefaults.standard.object(forKey: key) == nil, "\(key)") }
  }

  @Test func anEmptyOneReadsAsAnEmptySuite() {
    let defaults = MemoryDefaults(domain: "own")
    #expect(!defaults.bool(forKey: "a") && defaults.integer(forKey: "a") == 0 && defaults.string(forKey: "a") == nil)
    #expect(defaults.persistentDomain(forName: "own") == nil)
    defaults.set(1, forKey: "a")
    #expect(MemoryDefaults().object(forKey: "a") == nil, "two objects share nothing")
    defaults.set(nil, forKey: "a")
    defaults.set(2, forKey: "b")
    defaults.removeObject(forKey: "b")
    #expect(defaults.persistentDomain(forName: "own") == nil)
  }

  @Test func itAnswersForItsOwnDomainOnly() {
    let defaults = MemoryDefaults(domain: "own"), unnamed = MemoryDefaults()
    for each in [defaults, unnamed] { each.set(1, forKey: "a") }
    #expect(defaults.persistentDomain(forName: "own")?.keys.sorted() == ["a"])
    #expect(defaults.persistentDomain(forName: "other") == nil)
    #expect(unnamed.persistentDomain(forName: "own") == nil && unnamed.persistentDomain(forName: "") == nil)
  }

  /// Read back from a real suite on macOS 27.
  @Test(arguments: [("1", true, 1), ("true", true, 0), ("tRue", true, 0), ("YES", true, 0), ("0", false, 0),
                    ("3", false, 3), ("y", false, 0), ("no", false, 0), ("", false, 0), (" 1", false, 1),
                    ("01", false, 1), ("-4", false, -4), ("2.5", false, 0), ("12abc", false, 0),
                    ("12 ", false, 0), ("true ", false, 0), ("-99999999999", false, -2_147_483_648),
                    ("99999999999", false, 2_147_483_647)])
  func textReadsAsInASuite(_ text: String, _ bool: Bool, _ integer: Int) {
    let defaults = MemoryDefaults()
    defaults.set(text, forKey: "a")
    #expect(defaults.bool(forKey: "a") == bool)
    #expect(defaults.integer(forKey: "a") == integer)
  }

  @Test func registeredDefaultsStayInTheObject() {
    let defaults = MemoryDefaults(domain: "own"), key = "memoryDefaults.registered"
    defaults.register(defaults: [key: true])
    #expect(defaults.bool(forKey: key))
    #expect(defaults.stored.isEmpty && defaults.persistentDomain(forName: "own") == nil)
    defaults.set(false, forKey: key)
    #expect(!defaults.bool(forKey: key))
    defaults.removeObject(forKey: key)
    #expect(defaults.bool(forKey: key))
    #expect(MemoryDefaults().object(forKey: key) == nil && UserDefaults.standard.object(forKey: key) == nil)
  }

  @Test func aMutableValueIsCopiedWhenSet() {
    let defaults = MemoryDefaults(), list = NSMutableArray(array: ["a"])
    defaults.set(list, forKey: "list")
    list.add("b")
    #expect(defaults.stringArray(forKey: "list") == ["a"])
  }
}
