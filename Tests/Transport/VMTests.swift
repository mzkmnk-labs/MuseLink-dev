// Read the Muse Gadget SDK's VM selection vectors directly from its checkout.
import Foundation

private struct VMVectors: Decodable {
    struct Scenario: Decodable {
        struct Expected: Decodable {
            let vm_name: String
            let session_id: String?
        }

        let name: String
        let vms: [MuseVM]
        let preferred: String
        let expect: Expected
    }

    let cases: [Scenario]
}

@main
enum VMTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let vectors = try JSONDecoder().decode(VMVectors.self, from: data)
        guard !vectors.cases.isEmpty else {
            print("No VM selection cases found.")
            exit(1)
        }
        for scenario in vectors.cases {
            // MuseVM represents a missing session ID with an empty string.
            guard let selection = MuseVMSelector.select(from: scenario.vms, preferred: scenario.preferred),
                  selection.vm.vmName == scenario.expect.vm_name,
                  selection.sessionId == (scenario.expect.session_id ?? "") else {
                print("VM selection failed for \(scenario.name)")
                exit(1)
            }
        }
        print("Verified \(vectors.cases.count) VM selection cases.")
    }
}
