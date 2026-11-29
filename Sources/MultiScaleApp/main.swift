// multi-scale: one executable with three modes.
//
//   multi-scale                 the menu bar agent (what opening the app does)
//   multi-scale <command>       the command-line client, which talks to the agent
//   multi-scale restore-only    put every window back from the journal, then exit
//
// The virtual displays live in a second executable, multi-scale-keeper.

import Foundation
import MultiScaleCore

// A closed pipe on the other end of a socket must not kill the process.
signal(SIGPIPE, SIG_IGN)
setlinebuf(stdout)

switch CLI.parse(Array(CommandLine.arguments.dropFirst())) {
case .failure(let usage):
  FileHandle.standardError.write(Data((usage.terminalLines().joined(separator: "\n") + "\n").utf8))
  exit(UsageError.exitCode)

case .success(let command):
  switch command {
  case .agent(let foreground, let verbose):
    AgentMain.run(foreground: foreground, verbose: verbose)
  case .restoreOnly(let afterCrash, let afterQuit, let askedBy):
    RestoreOnly.run(afterCrash: afterCrash, afterQuit: afterQuit, askedBy: askedBy)
  case .gallery(let directory):
    Gallery.run(directory: directory)
  default:
    exit(CommandLineClient.run(command))
  }
}
