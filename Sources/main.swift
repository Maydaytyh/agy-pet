import Cocoa
import ServiceManagement

if CommandLine.arguments.contains("--unregister-login-item") {
    try? SMAppService.mainApp.unregister()
    exit(0)
}

let app = NSApplication.shared
let delegate = AgyPetAppDelegate()
app.delegate = delegate
app.run()
