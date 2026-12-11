import Foundation

let args = Array(CommandLine.arguments.dropFirst())

// `agent` is launchd starting the Firefox agent. Anything else is Firefox
// starting the Add to Firefox button's native host with its own arguments.
if args.first == "agent" { HelperAgent.run() }
exit(NativeHost.run(arguments: args))
