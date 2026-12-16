// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import SwiftUI

/// Routes documentation rendering before the app or its service lifecycle is created.
@main enum OpenSnekEntryPoint {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(where: { $0 == "--render-screenshots" || $0 == "--render-host-actions" }) else {
            OpenSnekApp.main()
            return
        }
        let option = arguments[index]
        guard arguments.count == index + 2 else {
            fputs("Usage: OpenSnek \(option) <output-directory>\n", stderr)
            exit(2)
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        OpenSnekAppearance.apply(to: application)
        application.finishLaunching()
        let directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        do { if option == "--render-host-actions" { try ScreenshotRenderer.renderHostActions(to: directory) } else { try ScreenshotRenderer.render(to: directory) } } catch {
            fputs("Screenshot rendering failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
