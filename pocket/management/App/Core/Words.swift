import Foundation

/// What both companions say, and when (words.json, pocket/companion): the ways a setup fails in plain words, what is
/// left to do on the phone, and how early Pocket is renewed. The one for Windows reads the same file.
struct Words: Decodable {
    /// A failure in plain words, with the setup step that puts it right.
    struct Problem: Decodable, Equatable {
        var id: String
        var on: String?         // only this companion's: "Mac" or "PC"
        var says: [String]
        var title: String
        var advice: String
        var step: String?
    }
    struct PhoneStep: Decodable, Equatable {
        enum When: String, Decodable { case free, developerModeOff }
        var when: When?
        var text: String
    }

    var renewWithinDays: Int
    var onThePhone: [PhoneStep]
    var problems: [Problem]

    static let shared: Words = {
        guard let url = Bundle.main.url(forResource: "words", withExtension: "json"), let data = try? Data(contentsOf: url),
              let words = try? JSONDecoder().decode(Words.self, from: data) else { fatalError("words.json is not in the app, or not as it should be") }
        return words
    }()

    /// What is left to do on the phone. (Developer Mode is on by then: the build needs it.)
    static func onThePhone(freeAccount: Bool) -> [String] {
        shared.onThePhone.filter { $0.when == nil || ($0.when == .free && freeAccount) }.map(\.text)
    }
}
