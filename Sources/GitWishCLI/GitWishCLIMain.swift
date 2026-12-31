import Foundation
import GitWishCore

@main
struct GitWishCLIMain {
    static func main() async {
        let stdinData: Data?
        if isatty(STDIN_FILENO) == 0 {
            stdinData = FileHandle.standardInput.readDataToEndOfFile()
        } else {
            stdinData = nil
        }

        let result = await CLIApp.run(
            arguments: Array(CommandLine.arguments.dropFirst()),
            stdinData: stdinData
        )
        if !result.stdout.isEmpty {
            let output = result.stdout.hasSuffix("\n") ? result.stdout : result.stdout + "\n"
            FileHandle.standardOutput.write(Data(output.utf8))
        }
        if !result.stderr.isEmpty {
            let errOut = result.stderr.hasSuffix("\n") ? result.stderr : result.stderr + "\n"
            FileHandle.standardError.write(Data(errOut.utf8))
        }
        exit(result.exitCode)
    }
}
