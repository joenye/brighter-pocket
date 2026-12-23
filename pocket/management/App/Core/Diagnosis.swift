import Foundation

/// A failure explained in plain words, with the setup step that fixes it.
struct Diagnosis: Equatable {
    var title: String
    var advice: String
    var step: SetupStep?
}

/// Recognises the common ways a build or install fails, from the command output and the build log it names.
enum Diagnoser {
    /// The diagnosis for a failure's output, or nil when it is none of the known ones (words.json).
    /// `freeTeam`: the chosen team is known to be a free one, whose log names "Personal Team" whatever went wrong.
    static func diagnose(_ output: String, source: URL?, freeTeam: Bool = false) -> Diagnosis? {
        let text = output + (namedLog(in: output, source: source).map { "\n" + $0 } ?? "")
        let problem = Words.shared.problems.first { problem in
            (problem.on ?? "Mac") == "Mac" && !(freeTeam && problem.id == "free-account")
                && problem.says.contains { text.localizedCaseInsensitiveContains($0) }
        }
        return problem.map {
            Diagnosis(title: $0.title, advice: $0.advice.replacingOccurrences(of: "{computer}", with: "Mac"), step: $0.step.flatMap(SetupStep.init(rawValue:)))
        }
    }

    /// The end of the full log a script names: "BUILD FAILED -> logs/install-….log".
    private static func namedLog(in output: String, source: URL?) -> String? {
        guard let source, let match = output.firstMatch(of: /->\s*(\S+\.log)/) else { return nil }
        let path = String(match.1)
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : source.appendingPathComponent(path)
        return (try? String(contentsOf: url, encoding: .utf8)).map { String($0.suffix(200_000)) }
    }
}
