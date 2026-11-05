import AwakeMCP
import Foundation

@main
struct AwakeMCPMain {
    static func main() async {
        do {
            try await runAwakeMCP()
        } catch {
            FileHandle.standardError.write(Data("awake-mcp: \(error)\n".utf8))
            exit(1)
        }
    }
}
