import Foundation

/// Firefox's profiles: the list in `profiles.ini`, and the databases in `Profile Groups`, where Firefox keeps the
/// profiles the user made in its own profile menu. Only the first profile of a group is in `profiles.ini`.
enum FirefoxProfiles {
  static let database = "places.sqlite"

  static func find(in folder: URL, scratchParent: URL) -> [BrowserProfile] {
    let text = (try? LimitedFile.read(folder.appendingPathComponent("profiles.ini"), limit: 1 << 20)) ?? Data()
    var found: [(name: String?, directory: URL)] = listed(in: String(decoding: text, as: UTF8.self)).map {
      ($0.name, $0.isRelative ? folder.appendingPathComponent($0.path) : URL(fileURLWithPath: $0.path))
    }
    for (name, path) in grouped(in: folder.appendingPathComponent("Profile Groups"), scratchParent: scratchParent) {
      let directory = folder.appendingPathComponent(path)
      // The group has the name the user sees.
      if let index = found.firstIndex(where: { same($0.directory, directory) }) {
        found[index].name = BrowserFinder.filled(name) ?? found[index].name
      } else {
        found.append((name, directory))
      }
    }
    return found.compactMap { name, directory in
      guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(database).path) else { return nil }
      return BrowserProfile(
        browser: .firefox, name: BrowserFinder.filled(name) ?? directory.lastPathComponent, directory: directory)
    }
  }

  private static func same(_ one: URL, _ other: URL) -> Bool {
    one.standardizedFileURL.path == other.standardizedFileURL.path
  }

  struct Listed: Equatable {
    var name: String?
    var path = ""
    var isRelative = true
  }

  /// The `[Profile...]` sections of `profiles.ini` that have a path.
  static func listed(in text: String) -> [Listed] {
    var result: [Listed] = []
    var isProfile = false
    for line in text.split(whereSeparator: \.isNewline) {
      let line = line.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("[") {
        isProfile = line.hasPrefix("[Profile")
        if isProfile { result.append(Listed()) }
        continue
      }
      guard isProfile, let mark = line.firstIndex(of: "=") else { continue }
      let value = String(line[line.index(after: mark)...])
      switch line[..<mark] {
      case "Name": result[result.count - 1].name = value
      case "Path": result[result.count - 1].path = value
      case "IsRelative": result[result.count - 1].isRelative = value != "0"
      default: break
      }
    }
    return result.filter { !$0.path.isEmpty }
  }

  /// Names and paths (relative to Firefox's folder) from every readable group database, read from copies.
  private static func grouped(in folder: URL, scratchParent: URL) -> [(name: String, path: String)] {
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
      .filter { $0.hasSuffix(".sqlite") }.sorted()
    guard !files.isEmpty,
      let copy = try? ArcProfileSnapshot.make(
        copying: files.map { .init(label: $0, candidates: [$0], hasCompanions: true) }, from: folder,
        scratchParent: scratchParent, operations: .live)
    else { return [] }
    defer { copy.remove() }
    var result: [(String, String)] = []
    for file in files {
      guard let url = copy.profiles.first?.copiedFile(file), let database = try? ChromiumDatabase(url: url),
        var rows = try? database.query("SELECT name, path FROM Profiles ORDER BY id", columns: ["name", "path"])
      else { continue }
      while (try? rows.next()) == true {
        if let name = rows.text("name"), let path = rows.text("path"), !path.isEmpty { result.append((name, path)) }
      }
    }
    return result
  }
}
