// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import SwiftUI

/// Stores OpenSnek app data.
struct OpenSnekApp: App {
    static let mainWindowID = "opensnek-editor"
    private static let minimumMainWindowWidth: CGFloat = 900
    private static let minimumMainWindowHeight: CGFloat = 600
    private static let defaultMainWindowWidth: CGFloat = 1250
    private static let defaultMainWindowHeight: CGFloat = 800

    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appLifecycle
    @Environment(\.openWindow) private var openWindow
    @State private var appState: AppState
    @State private var menuBar: ServiceMenuBarController?

    init() {
        let launchRole = OpenSnekProcessRole.current
        let isUITestRun: Bool
        let shouldCheckForUpdates: Bool
        #if DEBUG
            isUITestRun = OpenSnekUITestSupport.isEnabled
            if isUITestRun { OpenSnekUITestSupport.recordLaunch(role: launchRole) }
            shouldCheckForUpdates = !isUITestRun && ReleaseUpdateChecker.shouldCheckForUpdates()
        #else
            isUITestRun = false
            shouldCheckForUpdates = ReleaseUpdateChecker.shouldCheckForUpdates()
        #endif

        let coordinator = BackgroundServiceCoordinator.shared
        if launchRole.isService, !coordinator.acquireServiceInstanceLock() { exit(EXIT_SUCCESS) }
        let presentation = launchRole.isService || isUITestRun ? nil : ServiceLaunchPresentation.decode(ProcessInfo.processInfo.environment[ServiceLaunchPresentation.environmentKey], servicePID: coordinator.serviceProcessIdentifier)
        let backend = presentation.flatMap { _ in coordinator.publishedServiceBackend() }
        let initialAppState = AppState(launchRole: launchRole, backend: backend, shouldCheckForReleaseUpdates: shouldCheckForUpdates)
        if let presentation, backend != nil {
            initialAppState.runtimeStore.hidAccessStatus = presentation.hidAccessStatus
            initialAppState.deviceController.applyLaunchPresentation(presentation)
        }
        _appState = State(initialValue: initialAppState)
        if launchRole.isService {
            let controller = ServiceMenuBarController(deviceStore: initialAppState.deviceStore, editorStore: initialAppState.editorStore, runtimeStore: initialAppState.runtimeStore)
            _menuBar = State(initialValue: controller)
            DispatchQueue.main.async { [weak controller] in controller?.start() }
        }

        #if DEBUG
            if isUITestRun, !launchRole.isService {
                Task { @MainActor in
                    await initialAppState.runtimeController.start()
                    await initialAppState.runtimeController.refreshHIDAccessStatus(forceRefresh: false)
                }
            }
        #endif
    }

    var body: some Scene {
        WindowGroup("", id: Self.mainWindowID) {
            Group {
                if appState.runtimeStore.isServiceProcess {
                    ServiceWindowSuppressorView()
                } else {
                    let content = ContentView(deviceStore: appState.deviceStore, editorStore: appState.editorStore, runtimeStore: appState.runtimeStore)
                    content.frame(minWidth: Self.minimumMainWindowWidth, minHeight: Self.minimumMainWindowHeight).background(WindowChromeConfigurator(runtimeController: appState.runtimeController).frame(width: 0, height: 0)).onAppear {
                        appLifecycle.runtimeController = appState.runtimeController
                        appState.runtimeController.openEditorWindow = { [openWindow] in openWindow(id: Self.mainWindowID) }
                    }
                }
            }.openSnekFixedAppearance()
        }.defaultSize(width: Self.defaultMainWindowWidth, height: Self.defaultMainWindowHeight).onChange(of: appState.runtimeStore.isServiceProcess, initial: true) { _, isService in
            // A fresh foreground instance launched with arguments may receive no initial
            // window. Its first editor starts the bridge. Never reopen a window the user closed.
            guard !isService else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [openWindow, appLifecycle] in
                guard appLifecycle.runtimeController == nil, !NSApp.windows.contains(where: { $0.canBecomeMain }) else { return }
                openWindow(id: Self.mainWindowID)
            }
        }.commands { CommandGroup(replacing: .appSettings) { Button("Settings…") { if appState.runtimeStore.isServiceProcess { appState.runtimeStore.openSettingsFromService() } else { appState.runtimeController.requestSettingsInEditor() } }.keyboardShortcut(",", modifiers: .command) } }
    }
}

/// Stores service window suppressor view data.
private struct ServiceWindowSuppressorView: NSViewRepresentable {
    func makeNSView(context: Context) -> SuppressorView { SuppressorView() }

    func updateNSView(_ nsView: SuppressorView, context: Context) {}

    /// Coordinates suppressor view behavior.
    final class SuppressorView: NSView {
        private weak var suppressedWindow: NSWindow?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard let newWindow else { return }
            suppress(window: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            suppress(window: window)
        }

        private func suppress(window: NSWindow) {
            guard suppressedWindow !== window else { return }
            suppressedWindow = window

            // The service process uses a WindowGroup only to satisfy SwiftUI scene
            // requirements. Hide that transient window before AppKit can present it.
            window.alphaValue = 0
            window.hasShadow = false
            window.animationBehavior = .none
            window.ignoresMouseEvents = true
            window.orderOut(nil)

            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                window.orderOut(nil)
                window.close()
            }
        }
    }
}
