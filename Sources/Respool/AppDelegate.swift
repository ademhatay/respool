import AppKit
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var library: Library?
    private var controller: PanelController?
    private var statusItem: NSStatusItem?
    private var hotKeys: [HotKey] = []
    private var notifier: Notifier?
    private var observers = Set<AnyCancellable>()
    private var clock: Timer?
    private var onboarding: OnboardingController?
    private var switcher: SwitcherController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isAlreadyRunning() {
            NSApp.terminate(nil)
            return
        }

        let library: Library
        do {
            library = try Library()
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.launchFailed
            alert.informativeText = L10n.indexUnopened("\(error)")
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        let controller = PanelController(library: library)
        library.onOpen = { [weak controller, weak library] session, method in
            guard let library else { return }
            var method = method
            // A link into another organization does nothing; any other way of opening still works.
            if method == .automatic || method == .desktop, library.isInOtherOrganization(session.id) {
                guard library.opensOtherAccountsInTerminal else {
                    library.show(notice: Self.otherOrganizationNotice(for: session))
                    return
                }
                method = Opener.companionTerminal
            }
            controller?.dismiss()
            Opener.open(
                session, method: method, live: library.live[session.id], desktopID: library.desktopID(for: session.id)
            ) { outcome in
                switch outcome {
                case .failed:
                    controller?.present()
                    library.show(notice: L10n.chatFailed)
                case .opened, .alreadyInTerminal, .openedInEditor:
                    break
                }
            }
        }
        library.onOpenInDesktop = { [weak controller, weak library] session in
            guard let library else { return }
            if let live = library.live[session.id], live.isInTerminal {
                library.show(notice: L10n.chatOpenInTerminal)
                return
            }
            if library.isInOtherOrganization(session.id) {
                if library.opensOtherAccountsInTerminal {
                    library.open(session, with: Opener.companionTerminal)
                } else {
                    library.show(notice: Self.otherOrganizationNotice(for: session))
                }
                return
            }
            controller?.dismiss()
            Opener.openInDesktop(session, desktopID: library.desktopID(for: session.id)) { outcome in
                guard outcome == .failed else { return }
                controller?.present()
                library.show(notice: L10n.chatFailedInClaude)
            }
        }
        library.onStartSession = { [weak controller, weak library] folder, prompt, method in
            controller?.dismiss()
            guard Opener.startSession(in: folder, prompt: prompt, method: method) else {
                controller?.present()
                library?.show(notice: L10n.sessionFailed)
                return
            }
        }
        self.library = library
        self.controller = controller

        let notifier = Notifier(onOpen: { [weak library] sessionID in
            guard let library, let session = library.session(withID: sessionID) else { return }
            library.open(session)
        }, onPermission: { [weak controller, weak library] id, answer in
            if let answer { library?.answer(id, answer) } else { controller?.show() }
        })
        library.onPermission = { [weak notifier, weak library] request, session, live in
            guard library?.notificationsEnabled == true, live.map(Self.isInFront) != true else { return }
            notifier?.post(request, title: session?.title ?? URL(fileURLWithPath: request.cwd).lastPathComponent)
        }
        library.onPermissionGone = { [weak notifier] in notifier?.clear(permission: $0) }
        library.startPermissions()
        library.onAttention = { [weak notifier] id, session, live in
            // The session still counts toward the menu bar number.
            if Self.isInFront(live) { return }
            let body: String
            if live.state == .waiting {
                body = live.waitingFor.map(L10n.waitingFor) ?? L10n.waiting
            } else {
                body = L10n.finished
            }
            notifier?.post(sessionID: id, title: session?.title ?? "Claude Code", body: body)
        }
        self.notifier = notifier

        library.restoreTimer()
        installStatusItem()
        // The quick shortcuts open the panel if it is closed, then put the cursor in their field.
        func capture(_ action: @escaping (Library) -> Void) -> () -> Void {
            { [weak controller, weak library] in
                controller?.show()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if let library { action(library) }
                }
            }
        }
        let switcher = SwitcherController(library: library)
        switcher.onShowProject = { [weak controller, weak library] project in
            controller?.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { library?.showPage(of: project) }
        }
        self.switcher = switcher
        hotKeys = [
            HotKey(.panel) { [weak controller] in controller?.toggle() },
            HotKey(.switcher) { [weak switcher] in switcher?.toggle() },
            HotKey(.quickTask, action: capture { $0.quickTask() }),
            HotKey(.quickNote, action: capture { $0.quickNote() }),
        ]
        hotKeys.forEach(library.register)

        library.$attention
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusTitle() }
            .store(in: &observers)
        library.$opensInTabs
            .sink { Opener.usesTabs = $0 }
            .store(in: &observers)
        library.$usesEditorTerminal
            .sink { Opener.usesEditorTerminal = $0 }
            .store(in: &observers)
        library.$runningTimer
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusTitle() }
            .store(in: &observers)
        // Once a second, so the menu bar shows the timer moving. Idle unless a timer is running;
        // in the common modes, so it keeps ticking while a menu is open.
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            if self?.library?.runningTimer != nil { self?.updateStatusTitle() }
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
        // A sleeping Mac is not being worked on.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak library] _ in library?.pauseForSleep() }
        library.startMonitoring()

        let onboarding = OnboardingController(library: library)
        onboarding.onFinish = { [weak controller] in controller?.show() }
        library.onShowWelcome = { [weak controller, weak onboarding] in
            controller?.hide()
            onboarding?.show()
        }
        self.onboarding = onboarding

        // Loaded before the first screen, so the welcome can say what was found.
        library.reloadSync()
        if OnboardingController.isDue {
            onboarding.show()
        } else {
            controller.show()
        }
    }

    /// Whether the app that hosts the session is in front. It shows any change itself, so no
    /// banner is needed.
    private static func isInFront(_ live: LiveSession) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        guard live.isInTerminal else { return front?.bundleIdentifier == "com.anthropic.claudefordesktop" }
        return LiveSessions.hostApp(of: live.pid).map { $0.processIdentifier == front?.processIdentifier } ?? false
    }

    private static func otherOrganizationNotice(for session: SessionRecord) -> String {
        if let name = session.organizationName {
            return L10n.inAccount(name)
        }
        return L10n.inOtherAccount
    }

    /// Opening the app again (from Finder or Spotlight) brings the panel up.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if onboarding?.isShown != true { controller?.show() }
        return false
    }

    private func isAlreadyRunning() -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).count > 1
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Respool")
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Respool"
        }
        statusItem = item
    }

    /// Shows, next to the menu bar icon, how many sessions need attention and how long the
    /// timer has been running.
    private func updateStatusTitle() {
        guard let button = statusItem?.button, let library else { return }
        var parts: [String] = []
        if !library.attention.isEmpty { parts.append("\(library.attention.count)") }
        if let timer = library.runningTimer {
            // The shown timer's clock, and how many more projects are being timed beside it.
            let others = library.runningTimers.count - 1
            parts.append(Format.shortClock(Date().timeIntervalSince(timer.started)) + (others > 0 ? " +\(others)" : ""))
        }
        button.imagePosition = parts.isEmpty ? .imageOnly : .imageLeading
        button.title = parts.isEmpty ? "" : " " + parts.joined(separator: " · ")
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    }

    func applicationWillTerminate(_ notification: Notification) {
        library?.recordHeartbeatSync()
    }

    @objc private func statusItemClicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp, let statusItem else {
            controller?.toggle()
            return
        }
        let menu = NSMenu()
        let refresh = NSMenuItem(title: L10n.refresh, action: #selector(refresh), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)
        let login = NSMenuItem(title: L10n.launchAtLogin, action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refresh() {
        library?.refresh()
    }

    @objc private func toggleLoginItem() {
        library?.setLaunchesAtLogin(!LoginItem.isEnabled)
    }
}
