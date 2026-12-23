import Foundation

// One program with two names: `claude` starts Claude Code with the right
// profile, `claude-profile` shows and changes which one that is.
let name = URL(fileURLWithPath: CommandLine.arguments.first ?? "claude").lastPathComponent
do {
    if name == ProfileCommand.name {
        try ProfileCommand(Dispatcher()).run()
    } else {
        try Dispatcher().run()
    }
} catch {
    let command = name == ProfileCommand.name ? name : "claude"
    FileHandle.standardError.write(Data("\(command): \(error.localizedDescription)\n".utf8))
    exit((error as? ProfileCommand.Failure)?.status ?? 78)
}
