import AppKit

let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--sheet-dump"), args.count > idx + 1 {
    exit(DiagnosticsRunner.dumpSheet(to: args[idx + 1]))
}
if let idx = args.firstIndex(of: "--actions-dump"), args.count > idx + 1 {
    exit(DiagnosticsRunner.dumpActions(to: args[idx + 1]))
}
if let idx = args.firstIndex(of: "--toys-dump"), args.count > idx + 1 {
    exit(DiagnosticsRunner.dumpToys(to: args[idx + 1]))
}
if let idx = args.firstIndex(of: "--fx-dump"), args.count > idx + 1 {
    exit(DiagnosticsRunner.dumpElementFX(to: args[idx + 1]))
}
if let idx = args.firstIndex(of: "--icon-dump"), args.count > idx + 1 {
    exit(DiagnosticsRunner.dumpIcon(to: args[idx + 1]))
}
if let idx = args.firstIndex(of: "--avatars-dump"), args.count > idx + 1 {
    exit(DiagnosticsRunner.dumpAvatars(to: args[idx + 1]))
}
if args.contains("--selftest") || args.contains("--logictest") {
    exit(DiagnosticsRunner.runSelfTest())
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
