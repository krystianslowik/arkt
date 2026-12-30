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
    let defaults = MemoryDefaults()
    #expect(!defaults.bool(forKey: "a") && defaults.integer(forKey: "a") == 0 && defaults.string(forKey: "a") == nil)
    #expect(defaults.persistentDomain(forName: "any") == nil)
    defaults.set(1, forKey: "a")
    #expect(MemoryDefaults().object(forKey: "a") == nil, "two objects share nothing")
    defaults.set(nil, forKey: "a")
    defaults.set(2, forKey: "b")
    defaults.removeObject(forKey: "b")
    #expect(defaults.persistentDomain(forName: "any") == nil)
  }
}
