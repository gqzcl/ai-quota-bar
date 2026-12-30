import AppKit
import Darwin
import SwiftUI
import AIQuotaCore

@main
struct AIQuotaBarMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let statusItemAutosaveName: NSStatusItem.AutosaveName = "Item-0"
    private static let defaultPreferredPosition: Double = 380.0

    private let controller = AppController()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var statusMenu: NSMenu?
    private var badgeObserverTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPopover()
        observeMenuBarUpdates()
        controller.statusItemInfoProvider = { [weak self] in
            self?.statusItemInfo() ?? [:]
        }
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        badgeObserverTask?.cancel()
        controller.stop()
    }

    private func setupStatusItem() {
        UserDefaults.standard.register(defaults: [
            "NSStatusItem Preferred Position \(Self.statusItemAutosaveName)": Self.defaultPreferredPosition
        ])

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.statusItemAutosaveName
        item.behavior = []
        item.isVisible = true
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "AI Quota Bar")
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            updateStatusTitle(button: button)
        }
        statusItem = item

        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "立即刷新全部", action: #selector(menuRefreshAll), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let manageItem = NSMenuItem(title: "管理订阅与设置…", action: #selector(menuOpenManager), keyEquivalent: ",")
        manageItem.target = self
        menu.addItem(manageItem)

        let tokenStatsItem = NSMenuItem(title: "Token 消耗统计…", action: #selector(menuOpenTokenStats), keyEquivalent: "t")
        tokenStatsItem.target = self
        menu.addItem(tokenStatsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 AI Quota Bar", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusMenu = menu
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 400, height: 520)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(controller: controller) { [weak self] in
                self?.popover.performClose(nil)
            }
        )
    }

    private func observeMenuBarUpdates() {
        badgeObserverTask = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled {
                if let button = self.statusItem?.button {
                    self.updateStatusTitle(button: button)
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func statusItemInfo() -> [String: Any] {
        guard let item = statusItem else { return [:] }
        var info: [String: Any] = [
            "visible": item.isVisible,
            "autosaveName": item.autosaveName ?? Self.statusItemAutosaveName
        ]
        if let preferred = UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position \(Self.statusItemAutosaveName)") as? Double {
            info["preferredPosition"] = preferred
        }
        if let window = item.button?.window {
            let frame = window.frame
            info["x"] = Double(frame.origin.x)
            info["y"] = Double(frame.origin.y)
            info["width"] = Double(frame.size.width)
            info["height"] = Double(frame.size.height)
            info["screenWidth"] = Double(window.screen?.frame.width ?? NSScreen.main?.frame.width ?? 0)
        } else {
            info["screenWidth"] = Double(NSScreen.main?.frame.width ?? 0)
        }
        if !controller.remoteHosts.isEmpty {
            let remoteSummary: [[String: Any]] = controller.remoteHosts.map { host in
                let st = controller.remoteHostStatuses[host.id]
                var item: [String: Any] = [
                    "name": host.name,
                    "enabled": host.isEnabled,
                    "online": st?.isOnline ?? false,
                    "codexFiles": st?.codexFileCount ?? 0,
                    "agyFiles": st?.antigravityFileCount ?? 0,
                    "events": st?.eventCount ?? 0
                ]
                if let err = st?.errorMessage { item["error"] = err }
                return item
            }
            info["remoteHosts"] = remoteSummary
        }
        return info
    }

    private func updateStatusTitle(button: NSStatusBarButton) {
        let text = controller.menuBarBadgeText
        if let text = text, !text.isEmpty {
            button.title = " \(text)"
        } else {
            button.title = ""
        }
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            if let menu = statusMenu, let button = statusItem?.button {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
            }
            return
        }

        if popover.isShown {
            popover.performClose(sender)
        } else {
            if let button = statusItem?.button {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    @objc private func menuRefreshAll() {
        Task { await controller.refreshAll() }
    }

    @objc private func menuOpenManager() {
        popover.performClose(nil)
        controller.openManagerWindow()
    }

    @objc private func menuOpenTokenStats() {
        popover.performClose(nil)
        controller.openTokenStatsWindow()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
