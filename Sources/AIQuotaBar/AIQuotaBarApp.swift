import AppKit
import SwiftUI
import AIQuotaCore

@main
struct AIQuotaBarMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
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
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        badgeObserverTask?.cancel()
        controller.stop()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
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
