import AppKit

let app = NSApplication.shared
let arguments = CommandLine.arguments
if arguments.count == 4, arguments[1] == "--render" {
    // Developer check: draw one file to a PNG without opening a window on screen.
    app.setActivationPolicy(.prohibited)
    await renderToPNG(URL(fileURLWithPath: arguments[2]), output: URL(fileURLWithPath: arguments[3]))
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
