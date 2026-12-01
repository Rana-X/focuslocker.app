import AppKit
import Combine

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var siteBlockerModel: SiteBlockerModel!
    private let navigation = ManagerNavigation()
    private var managerWindowController: ManagerWindowController!
    private var lockEnforcer: LockEnforcer!
    private var helperRegistrationController: HelperRegistrationController!
    private var agentXPCClient: AgentXPCClient!
    private var updaterController: UpdaterController!
    private var helperSyncTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var distributedObservers: [NSObjectProtocol] = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        configureMainMenu()

        #if DEBUG
        if let demo = DemoMode.fromLaunchArguments() {
            launchDemo(demo)
            return
        }
        #endif

        LegacyGuardianCleanup.clearIfPresent()

        let lockStore = LockStore()
        lockStore.migrateLegacyDefaultsIfNeeded()

        let model = AppModel(lockStore: lockStore)
        model.retryBackgroundHelper = { [weak self] in
            self?.retryBackgroundHelper()
        }

        let siteBlockerModel = SiteBlockerModel()
        let managerWindowController = ManagerWindowController(
            model: model,
            siteModel: siteBlockerModel,
            navigation: navigation
        )
        let lockEnforcer = LockEnforcer(model: model)
        let helperRegistrationController = HelperRegistrationController()
        let agentXPCClient = AgentXPCClient()
        let updaterController = UpdaterController()

        self.model = model
        self.siteBlockerModel = siteBlockerModel
        self.managerWindowController = managerWindowController
        self.lockEnforcer = lockEnforcer
        self.helperRegistrationController = helperRegistrationController
        self.agentXPCClient = agentXPCClient
        self.updaterController = updaterController
        model.checkForUpdates = { [weak updaterController] in
            updaterController?.checkForUpdates()
        }

        model.refreshCatalog()
        model.startMonitoringLockState()
        observeDistributedNotifications()
        bindLockState()
        lockEnforcer.start()
        syncBackgroundLocking(pushState: model.hasActiveLocks)
        showManager()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showManager()
        return true
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }

    public func applicationWillTerminate(_ notification: Notification) {
        helperSyncTask?.cancel()
        let center = DistributedNotificationCenter.default()
        for observer in distributedObservers {
            center.removeObserver(observer)
        }
        distributedObservers.removeAll()
        model?.stopMonitoringLockState()
        lockEnforcer?.stop()
    }

    @objc
    private func openLockerFromMenu() {
        showManager()
    }

    @objc
    private func terminateFromMenu() {
        NSApp.terminate(nil)
    }

    @objc
    private func checkForUpdatesFromMenu() {
        updaterController?.checkForUpdates()
    }

    @objc
    private func retryBackgroundHelperFromMenu() {
        guard helperRegistrationController != nil else { return }
        retryBackgroundHelper()
    }

    @objc
    private func showWebsitesFromMenu() { show(tab: .websites) }

    @objc
    private func showAppsFromMenu() { show(tab: .apps) }

    @objc
    private func showVaultFromMenu() { show(tab: .vault) }

    @objc
    private func showAboutFromMenu() { AboutInfo.showAboutPanel() }

    @objc
    private func showSettingsFromMenu() { show(tab: .settings) }

    private func show(tab: ManagerTab) {
        navigation.tab = tab
        showManager()
    }

    @objc
    private func resetFocusLockerFromMenu() {
        guard helperRegistrationController != nil else { return }
        model.disableAllLocks()
        _ = helperRegistrationController.syncRegistration(
            hasActiveLocks: false,
            mainAppBundleURL: Bundle.main.bundleURL
        )
        try? FileManager.default.removeItem(at: SupportPaths.agentEndpointURL)
        refreshBackgroundStatus()
    }

    private func showManager() {
        managerWindowController.showWindowAndActivate()
    }

    private func bindLockState() {
        model.$lockedBundleIDs
            .dropFirst()
            .sink { [weak self] lockedBundleIDs in
                guard let self else { return }
                DispatchQueue.main.async { [lockedBundleIDs] in
                    self.syncBackgroundLocking(pushState: !lockedBundleIDs.isEmpty)
                }
            }
            .store(in: &cancellables)
    }

    private func syncBackgroundLocking(pushState: Bool) {
        helperSyncTask?.cancel()

        let status = helperRegistrationController.syncRegistration(
            hasActiveLocks: model.hasActiveLocks,
            mainAppBundleURL: Bundle.main.bundleURL
        )
        model.updateBackgroundAgentStatus(status)

        guard pushState, model.hasActiveLocks else {
            refreshBackgroundStatus()
            return
        }

        guard agentXPCClient.hasPublishedEndpoint else {
            refreshBackgroundStatus()
            lockEnforcer.checkRunningApplications()
            return
        }

        let lockedBundleIDs = model.lockedBundleIDs
        helperSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self?.agentXPCClient.setLockedApps(lockedBundleIDs) { _ in
                Task { @MainActor [weak self] in
                    self?.refreshBackgroundStatus()
                    self?.lockEnforcer.checkRunningApplications()
                }
            }
        }
    }

    private func retryBackgroundHelper() {
        let status = helperRegistrationController.syncRegistration(
            hasActiveLocks: model.hasActiveLocks,
            mainAppBundleURL: Bundle.main.bundleURL,
            forceLaunch: true
        )
        model.updateBackgroundAgentStatus(status)
        if model.hasActiveLocks {
            syncBackgroundLocking(pushState: true)
        }
    }

    private func refreshBackgroundStatus() {
        let registrationStatus = helperRegistrationController.currentStatus(hasActiveLocks: model.hasActiveLocks)
        model.updateBackgroundAgentStatus(registrationStatus)

        guard model.hasActiveLocks, agentXPCClient.hasPublishedEndpoint else { return }

        agentXPCClient.getStatus { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case let .success(state):
                    self.model.updateBackgroundAgentStatus(
                        state.isLockingEnabled && !state.lockedBundleIDs.isEmpty ? .running : registrationStatus
                    )
                case .failure:
                    self.model.updateBackgroundAgentStatus(registrationStatus)
                }
            }
        }
    }

    private func observeDistributedNotifications() {
        let center = DistributedNotificationCenter.default()

        distributedObservers = [
            center.addObserver(forName: FocusLockerNotifications.helperStatusDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshBackgroundStatus()
                }
            },
            center.addObserver(forName: FocusLockerNotifications.openManager, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.showManager()
                }
            }
        ]
    }

    private func configureMainMenu() {
        let mainMenu = NSMenu()

        // App menu.
        let appMenu = NSMenu()
        appMenu.addItem(menuItem("About Focus Locker", #selector(showAboutFromMenu)))
        appMenu.addItem(menuItem("Check for Updates…", #selector(checkForUpdatesFromMenu)))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Settings…", #selector(showSettingsFromMenu), key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Turn Off All App Locks", #selector(disableAllLocksFromMenu)))
        appMenu.addItem(menuItem("Restart Background Helper", #selector(retryBackgroundHelperFromMenu)))
        appMenu.addItem(menuItem("Reset App Locking", #selector(resetFocusLockerFromMenu)))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Focus Locker", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Quit Focus Locker", #selector(terminateFromMenu), key: "q"))
        addSubmenu(appMenu, title: "Focus Locker", to: mainMenu)

        // Edit menu, so copy and paste work in text fields.
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        addSubmenu(editMenu, title: "Edit", to: mainMenu)

        // View menu: the four screens.
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(menuItem("Websites", #selector(showWebsitesFromMenu), key: "1"))
        viewMenu.addItem(menuItem("Apps", #selector(showAppsFromMenu), key: "2"))
        viewMenu.addItem(menuItem("Vault", #selector(showVaultFromMenu), key: "3"))
        viewMenu.addItem(menuItem("Settings", #selector(showSettingsFromMenu), key: "4"))
        addSubmenu(viewMenu, title: "View", to: mainMenu)

        // Window menu.
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(menuItem("Open Focus Locker", #selector(openLockerFromMenu), key: "o"))
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        addSubmenu(windowMenu, title: "Window", to: mainMenu)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func addSubmenu(_ menu: NSMenu, title: String, to mainMenu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        mainMenu.addItem(item)
    }

    @objc
    private func disableAllLocksFromMenu() {
        model.disableAllLocks()
        guard helperRegistrationController != nil else { return }
        refreshBackgroundStatus()
    }

    #if DEBUG
    /// Demo data for design review and screenshots. Touches nothing outside a temp folder:
    /// no daemon, no helper, no updater, no real lock list.
    private func launchDemo(_ demo: DemoMode) {
        if let path = demo.menuIconPath {
            DemoMode.renderMenuIconPreview(to: path)
            NSApp.terminate(nil)
            return
        }
        if let appearance = demo.appearance {
            NSApp.appearance = NSAppearance(named: appearance)
        }
        if demo.showAbout {
            AboutInfo.showAboutPanel()
            if let path = demo.snapshotPath {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    DemoMode.snapshotAboutPanel(to: path)
                    NSApp.terminate(nil)
                }
            }
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FocusLockerDemo", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "com.focuslocker.demo") ?? .standard
        let lockStore = LockStore(userDefaults: defaults, lockStateURL: folder.appendingPathComponent("locks.json"))
        let model = AppModel(lockStore: lockStore, broadcastsChanges: false)
        model.refreshCatalog()
        model.setLockedBundleIDs(demo.lockedApps(in: model.displayedApps.map(\.bundleID)))
        model.updateBackgroundAgentStatus(.running)

        let siteModel = SiteBlockerModel()
        demo.apply(to: siteModel)

        if let appearance = demo.appearance {
            NSApp.appearance = NSAppearance(named: appearance)
        }

        navigation.tab = demo.tab
        self.model = model
        self.siteBlockerModel = siteModel
        managerWindowController = ManagerWindowController(model: model, siteModel: siteModel, navigation: navigation)
        showManager()

        if let sheet = demo.vaultSheet {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [navigation] in
                navigation.vaultSheet = sheet
            }
        }
        if demo.showTapSheet {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [navigation] in
                navigation.showTapChallenge = true
            }
        }
        if let path = demo.snapshotPath, let window = managerWindowController.window {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                DemoMode.snapshot(window: window, to: path)
                NSApp.terminate(nil)
            }
        }
    }
    #endif
}
