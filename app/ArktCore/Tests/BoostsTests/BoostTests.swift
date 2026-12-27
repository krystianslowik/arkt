import Boosts
import Foundation
import Testing

struct BoostTests {
  static let full = Boost(site: "fieldguide.example", isOn: false, pageColor: "paper", font: "serif",
                          hidden: [.init(selector: "div.signup", name: "Newsletter banner")],
                          css: "p { hyphens: auto }", script: "run()", scriptSchemes: ["https"],
                          scriptDraft: "run(1)")

  @Test func everyFieldComesBack() throws {
    #expect(try JSONDecoder().decode(Boost.self, from: JSONEncoder().encode(Self.full)) == Self.full)
  }

  @Test func missingFieldsHaveTheirDefaults() throws {
    let boost = try JSONDecoder().decode(Boost.self, from: Data(#"{"site":"a.example","added later":1}"#.utf8))
    #expect(boost == Boost(site: "a.example"))
    #expect(boost.isOn)
    #expect(boost.scriptSchemes.isEmpty, "such a script runs nowhere")
  }

  /// A default here would take the code away with the next save.
  @Test func aFieldOfAnotherTypeFailsTheBoost() {
    for text in [#"{"css":"x"}"#, #"{"site":"a.example","css":1}"#, #"{"site":"a.example","script":["x"]}"#] {
      #expect(throws: DecodingError.self, "\(text)") { try JSONDecoder().decode(Boost.self, from: Data(text.utf8)) }
    }
  }
}
