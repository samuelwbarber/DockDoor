import AppKit
import Network
import SwiftUI

enum LimpetTabs {
    static let bundleID = "io.github.samuelwbarber.limpet"

    typealias Tab = LimpetTab
    /// New agent tabs from the panel start in this project.
    static let launcherFolder = "~/DockDoor"

    struct Reply: Decodable {
        let ok: Bool
        let tabs: [Tab]?
        let now: Double?
    }

    private struct Request: Encodable {
        let action: String
        let id: Int?
        let agent: String?
        let folder: String?
    }

    static var runningApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    static func socketURL(pid: pid_t) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("limpet/dockdoor-\(pid).sock")
    }

    static func request(_ action: String, id: Int? = nil, agent: String? = nil, folder: String? = nil, pid: pid_t) async throws -> Reply {
        var request = try JSONEncoder().encode(Request(action: action, id: id, agent: agent, folder: folder))
        request.append(10)
        let message = request
        let socket = NWConnection(to: .unix(path: socketURL(pid: pid).path), using: .tcp)
        let queue = DispatchQueue(label: "DockDoor.LimpetRequest")
        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            func finish(_ result: Result<Reply, Error>) {
                guard !finished else { return }
                finished = true
                socket.stateUpdateHandler = nil
                socket.cancel()
                continuation.resume(with: result)
            }
            socket.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    socket.send(content: message, completion: .contentProcessed { error in
                        if let error { finish(.failure(error)) }
                    })
                    // Limpet ends its side of the stream after one bounded JSON reply.
                    socket.receive(minimumIncompleteLength: 262144, maximumLength: 262144) { data, _, complete, error in
                        if let error { finish(.failure(error)); return }
                        guard complete, let data else { finish(.failure(CocoaError(.fileReadCorruptFile))); return }
                        finish(Result { try JSONDecoder().decode(Reply.self, from: data) })
                    }
                case let .failed(error), let .waiting(error): finish(.failure(error))
                default: break
                }
            }
            socket.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 4) { finish(.failure(URLError(.timedOut))) }
        }
    }

    @MainActor static func open() async throws -> NSRunningApplication {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw CocoaError(.fileNoSuchFile) }
        return try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

// Limpet 0.1.7 already exposes its tab strip to Accessibility, including a stable
// session ID. This lets open terminals keep running while a bridge update is staged.
private actor LimpetAccessibility {
    static let shared = LimpetAccessibility()

    private struct Entry {
        let tab: LimpetTabs.Tab
        let window: AXUIElement
        let control: AXUIElement
    }

    private func tabStrip(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 14 else { return nil }
        if (try? element.role()) == "AXWebArea" {
            let bar = (try? element.children())?.first { domID($0) == "tabbar" }
            return (try? bar?.children())?.first { domID($0) == "tabstrip" }
        }
        for child in (try? element.children()) ?? [] {
            if let strip = tabStrip(child, depth: depth + 1) { return strip }
        }
        return nil
    }

    private func domID(_ element: AXUIElement) -> String? {
        try? element.attribute("AXDOMIdentifier", String.self)
    }

    private func entries(pid: pid_t) -> [Entry] {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.3)
        let groups: [[Entry]] = ((try? root.windows()) ?? []).compactMap { window in
            guard let strip = tabStrip(window), let controls = try? strip.children() else { return nil }
            return controls.compactMap { control in
                guard let identifier = domID(control), identifier.hasPrefix("session-tab-"),
                      let id = Int(identifier.dropFirst("session-tab-".count)) else { return nil }
                // The accessible name of the tab includes the close button as well.
                // Limpet labels that button "Close <tab title>" independently of its layout.
                let close = (try? control.children())?.first { (try? $0.role()) == kAXButtonRole }
                let closeLabel = try? close?.attribute(kAXDescriptionAttribute, String.self)
                let title: String
                if let closeLabel, closeLabel.hasPrefix("Close ") { title = String(closeLabel.dropFirst(6)) }
                else { title = (try? control.title()) ?? "Limpet" }
                let selected = (try? control.attribute(kAXValueAttribute, NSNumber.self))?.boolValue == true
                return Entry(tab: .init(id: id, title: title, subtitle: "Terminal", status: selected ? "Selected" : ""), window: window, control: control)
            }
        }
        return groups.sorted { ($0.map(\.tab.id).min() ?? 0) < ($1.map(\.tab.id).min() ?? 0) }.flatMap { $0 }
    }

    func tabs(pid: pid_t) -> [LimpetTabs.Tab] { entries(pid: pid).map(\.tab) }

    func focus(id: Int, pid: pid_t) -> Bool {
        guard let entry = entries(pid: pid).first(where: { $0.tab.id == id }),
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == LimpetTabs.bundleID else { return false }
        if (try? entry.window.attribute(kAXMinimizedAttribute, Bool.self)) == true { try? entry.window.setAttribute(kAXMinimizedAttribute, false) }
        app.unhide()
        app.activate(options: [.activateIgnoringOtherApps])
        AXUIElementPerformAction(entry.window, kAXRaiseAction as CFString)
        return AXUIElementPerformAction(entry.control, kAXPressAction as CFString) == .success
    }
}

struct LimpetTabsView: View {
    let screen: NSScreen
    let dockItem: AXUIElement
    let dockPosition: DockPosition
    @State private var tabs: [LimpetTabs.Tab] = []
    @State private var now: Double = 0
    @State private var ownerPID: pid_t?
    @State private var legacy = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        BaseHoverContainer(bestGuessMonitor: screen, content: {
            LimpetPanelContent(
                tabs: tabs, now: now, running: ownerPID != nil, legacy: legacy, busy: busy,
                launcherFolder: (LimpetTabs.launcherFolder as NSString).lastPathComponent, error: error,
                onSelect: { run(.focus($0)) }, onNew: { run(.new($0)) }, onOpen: openLimpet
            )
            .overlay {
                WindowDismissalContainer(appName: "Limpet", bestGuessMonitor: screen, dockPosition: dockPosition,
                                         dockItemElement: dockItem, minimizeAllWindowsCallback: { _ in })
                    .allowsHitTesting(false)
            }
        }, isWidget: true, backgroundAppearance: .resolve())
        .task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
        .onChange(of: tabs.map(\.id)) { _ in resize() }
        .onChange(of: tabs.map { $0.preview?.isEmpty ?? true }) { _ in resize() }
        .onChange(of: tabs.map(\.group)) { _ in resize() }
        .onChange(of: error) { _ in resize() }
        .onChange(of: legacy) { _ in resize() }
    }

    @MainActor private func refresh() async {
        let pid = LimpetTabs.runningApp?.processIdentifier
        var reply: LimpetTabs.Reply?
        if let pid, FileManager.default.fileExists(atPath: LimpetTabs.socketURL(pid: pid).path) {
            reply = try? await LimpetTabs.request("list", pid: pid)
        }
        // A Limpet started before the bridge existed: read its tab strip instead.
        var next = reply?.tabs
        let oldBridge = next != nil && next?.contains { $0.state != nil } == false && next?.isEmpty == false
        if let pid, next == nil { next = await LimpetAccessibility.shared.tabs(pid: pid) }
        guard !Task.isCancelled else { return }
        ownerPID = pid
        now = reply?.now ?? Date().timeIntervalSince1970 * 1000
        if next != tabs { tabs = next ?? [] }
        legacy = pid != nil && (reply?.tabs == nil || oldBridge)
    }

    private enum Action { case focus(LimpetTabs.Tab), new(String?) }

    private func run(_ action: Action) {
        guard !busy else { return }
        busy = true
        error = nil
        let expectedPID = ownerPID
        let accessibilityOnly = legacy && tabs.allSatisfy { $0.state == nil }
        Task { @MainActor in
            defer { busy = false }
            do {
                switch action {
                case let .focus(tab):
                    guard let pid = expectedPID, pid == LimpetTabs.runningApp?.processIdentifier else { throw CocoaError(.userCancelled) }
                    if accessibilityOnly, !FileManager.default.fileExists(atPath: LimpetTabs.socketURL(pid: pid).path) {
                        guard await LimpetAccessibility.shared.focus(id: tab.id, pid: pid) else { throw CocoaError(.userCancelled) }
                    } else {
                        guard try await LimpetTabs.request("focus", id: tab.id, pid: pid).ok else { throw CocoaError(.userCancelled) }
                    }
                case let .new(agent):
                    let pid: pid_t
                    if let running = LimpetTabs.runningApp { pid = running.processIdentifier }
                    else { pid = try await LimpetTabs.open().processIdentifier }
                    for _ in 0..<40 {
                        if FileManager.default.fileExists(atPath: LimpetTabs.socketURL(pid: pid).path) { break }
                        try await Task.sleep(nanoseconds: 150_000_000)
                    }
                    guard try await LimpetTabs.request("new", agent: agent, folder: LimpetTabs.launcherFolder, pid: pid).ok else {
                        throw CocoaError(.fileReadUnknown)
                    }
                }
                SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
            } catch {
                switch action {
                case .focus: self.error = String(localized: "That tab has closed.")
                case .new: self.error = String(localized: "Couldn’t start a new tab. Quit and reopen Limpet if this keeps happening.")
                }
                await refresh()
            }
        }
    }

    private func openLimpet() {
        SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
        Task { @MainActor in
            do { _ = try await LimpetTabs.open() } catch { self.error = String(localized: "Couldn’t open Limpet.") }
        }
    }

    private func resize() {
        SharedPreviewWindowCoordinator.activeInstance?.windowSwitcherCoordinator.onFrameRefreshNeeded?()
    }
}
