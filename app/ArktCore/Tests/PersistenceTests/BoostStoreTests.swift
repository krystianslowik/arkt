import Boosts
import Foundation
import GRDB
import Testing
@testable import Persistence

struct BoostStoreTests {
  static let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
  static let first = Boost(site: "a.example", css: "p { color: red }")
  static let second = Boost(site: "b.example", isOn: false, pageColor: "night", script: "run()")

  private func set(_ value: String, for key: String, in database: ArktDatabase) async throws {
    try await database.writer.write { db in
      try db.execute(sql: "INSERT OR REPLACE INTO setting (key, value, updated_at) VALUES (?, ?, 0)",
                     arguments: [key, Data(value.utf8)])
    }
  }

  private func value(of key: String, in database: ArktDatabase) async throws -> String? {
    try await database.writer.read { db in
      try Data.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
    }.map { String(decoding: $0, as: UTF8.self) }
  }

  @Test func boostsAreStoredBySite() async throws {
    let store = BoostStore(database: try ArktDatabase.inMemory())
    #expect(try await store.loadBoosts().isEmpty)
    try await store.save(Self.second, at: Self.date)
    try await store.save(Self.first, at: Self.date)
    #expect(try await store.loadBoosts() == [Self.first, Self.second])
    var changed = Self.first
    changed.css = ""
    try await store.save(changed, at: Self.date)
    #expect(try await store.loadBoosts() == [changed, Self.second])
    try await store.removeBoost(of: "a.example")
    #expect(try await store.loadBoosts() == [Self.second])
  }

  @Test func otherSettingsAreNoBoosts() async throws {
    let database = try ArktDatabase.inMemory()
    for key in ["boost", "boost0", "boosts/x", "archive.settings"] {
      try await set(#"{"site":"x"}"#, for: key, in: database)
    }
    #expect(try await BoostStore(database: database).loadBoosts().isEmpty)
  }

  @Test func anUnreadableBoostStaysAndHarmsNoOther() async throws {
    let database = try ArktDatabase.inMemory(), store = BoostStore(database: database)
    try await store.save(Self.second, at: Self.date)
    try await set("not json", for: "boost/a.example", in: database)
    #expect(try await store.loadBoosts() == [Self.second])
    #expect(try await value(of: "boost/a.example", in: database) == "not json")
    try await store.save(Self.first, at: Self.date)
    #expect(try await store.loadBoosts() == [Self.first, Self.second])
    #expect(try await value(of: "unreadable-boost/a.example", in: database) == "not json")
    for text in ["second", "third"] {
      try await set(text, for: "boost/a.example", in: database)
      try await store.save(Self.first, at: Self.date)
    }
    #expect(try await value(of: "unreadable-boost/a.example", in: database) == "not json")
    #expect(try await value(of: "unreadable-boost/a.example#2", in: database) == "second")
    #expect(try await value(of: "unreadable-boost/a.example#3", in: database) == "third")
  }

  @Test func aBoostUnderAnotherSitesKeyIsNotLoaded() async throws {
    let database = try ArktDatabase.inMemory()
    try await set(#"{"site":"bank.example","script":"run()"}"#, for: "boost/a.example", in: database)
    #expect(try await BoostStore(database: database).loadBoosts().isEmpty)
  }

  @Test func aChangedBoostChangesTheBackupsContent() async throws {
    let database = try ArktDatabase.inMemory()
    let before = try Backups.Content(of: database.writer)
    try await BoostStore(database: database).save(Self.first, at: Self.date)
    #expect(try Backups.Content(of: database.writer) != before)
  }
}
