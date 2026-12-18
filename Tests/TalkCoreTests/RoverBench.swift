import Foundation
import Testing
@testable import TalkCore

/// Сборка ROVER-гипотез из готовых для замера (tools/bench): ROVER_DIR=<папка с ref.json и hyp/>
/// ROVER_SETS="v3_rnnt,v3_ctc,whisper-turbo;..." swift test --filter RoverBench
@Test(.enabled(if: ProcessInfo.processInfo.environment["ROVER_DIR"] != nil))
func roverBench() throws {
    let env = ProcessInfo.processInfo.environment
    let dir = URL(fileURLWithPath: env["ROVER_DIR"]!)
    struct Ref: Decodable { var file: String }
    struct Hyp: Codable { var took: Double; var hyp: [String: String] }
    let refs = try JSONDecoder().decode([Ref].self, from: Data(contentsOf: dir.appendingPathComponent("ref.json")))
    for set in (env["ROVER_SETS"] ?? "").split(separator: ";") {
        let models = set.split(separator: ",").map(String.init)
        let hyps = try models.map { try JSONDecoder().decode(Hyp.self, from: Data(contentsOf: dir.appendingPathComponent("hyp/\($0).json"))).hyp }
        var out: [String: String] = [:]
        for r in refs {
            out[r.file] = Vote.join(Vote.words(hyps.map { $0[r.file] ?? "" })).text
        }
        let name = "rover:" + models.joined(separator: "+")
        try JSONEncoder().encode(Hyp(took: 0, hyp: out)).write(to: dir.appendingPathComponent("hyp/\(name).json"))
    }
}
