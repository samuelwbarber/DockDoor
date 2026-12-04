import AppKit
import Network
import SwiftUI

enum LimpetTabs {
    static let bundleID = "io.github.samuelwbarber.limpet"

    struct Tab: Decodable, Equatable, Identifiable {
        let id: Int
        let title: String
        let subtitle: String
        let status: String
    }

    struct Reply: Decodable {
        let ok: Bool
        let tabs: [Tab]?
    }

    private struct Request: Encodable {
        let action: String
        let id: Int?
    }

    static var runningApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    static func socketURL(pid: pid_t) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("limpet/dockdoor-\(pid).sock")
    }

    static func request(_ action: String, id: Int? = nil, pid: pid_t) async throws -> Reply {
        var request = try JSONEncoder().encode(Request(action: action, id: id))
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

struct LimpetTabsView: View {
    let screen: NSScreen
    let dockItem: AXUIElement
    let dockPosition: DockPosition
    @State private var tabs: [LimpetTabs.Tab] = []
    @State private var ownerPID: pid_t?
    @State private var hovered: Int?
    @State private var launcherHovered = false
    @State private var unavailable = false
    @State private var busy = false
    @State private var error: String?

    private static let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LimpetTabs.bundleID)
        .map { NSWorkspace.shared.icon(forFile: $0.path) }

    var body: some View {
        BaseHoverContainer(bestGuessMonitor: screen, content: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if let image = Self.icon {
                        Image(nsImage: image).resizable().frame(width: 23, height: 23)
                    }
                    Text("Limpet").font(.headline)
                    Spacer()
                }
                .padding(.horizontal, 7).padding(.bottom, 3)
                if !tabs.isEmpty {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(tabs) { tab in tabButton(tab) }
                        }
                    }
                    .frame(height: min(CGFloat(tabs.count * 42), min(252, screen.visibleFrame.height * 0.45)))
                } else if unavailable {
                    Text("Relaunch the updated Limpet to see its tabs.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7)
                }
                Divider()
                Button { run(nil) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "pin").foregroundStyle(.secondary)
                        Text("Codex in DockDoor")
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        else { Image(systemName: "plus").foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 7).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(launcherHovered ? 0.09 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy || unavailable)
                .onHover { launcherHovered = $0 }
                .help(Text("Start a new Codex tab in the DockDoor project"))
                if let error { Text(verbatim: error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7) }
            }
            .padding(9).frame(width: 286)
            .overlay {
                WindowDismissalContainer(appName: "Limpet", bestGuessMonitor: screen, dockPosition: dockPosition,
                                         dockItemElement: dockItem, minimizeAllWindowsCallback: { _ in })
                    .allowsHitTesting(false)
            }
        }, isWidget: true, backgroundAppearance: .resolve())
        .contentShape(Rectangle())
        .onTapGesture {
            Task {
                do {
                    _ = try await LimpetTabs.open()
                    SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
                } catch { self.error = String(localized: "Couldn’t open Limpet.") }
            }
        }
        .task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(nanoseconds: 850_000_000) } catch { return }
            }
        }
        .onChange(of: tabs.count) { _ in resize() }
        .onChange(of: error) { _ in resize() }
        .onChange(of: unavailable) { _ in resize() }
    }

    private func tabButton(_ tab: LimpetTabs.Tab) -> some View {
        Button { run(tab) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tab.title).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: tab.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 3)
                HStack(spacing: 5) {
                    if tab.status == "Needs input" || tab.status == "Working" {
                        Circle().fill(tab.status == "Needs input" ? Color.orange : .blue).frame(width: 6, height: 6)
                    }
                    Text(verbatim: tab.status).font(.caption).foregroundStyle(.secondary)
                }.fixedSize()
            }
            .padding(.horizontal, 7).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovered == tab.id ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { inside in
            if inside { hovered = tab.id } else if hovered == tab.id { hovered = nil }
        }
        .accessibilityLabel(Text(verbatim: [tab.title, tab.subtitle, tab.status].joined(separator: ", ")))
    }

    @MainActor private func refresh() async {
        let pid = LimpetTabs.runningApp?.processIdentifier
        var next: [LimpetTabs.Tab]?
        if let pid { next = try? await LimpetTabs.request("list", pid: pid).tabs }
        guard !Task.isCancelled else { return }
        ownerPID = pid
        tabs = next ?? []
        unavailable = pid != nil && next == nil
    }

    private func run(_ tab: LimpetTabs.Tab?) {
        guard !busy else { return }
        busy = true
        error = nil
        let expectedPID = ownerPID
        Task { @MainActor in
            defer { busy = false }
            do {
                let pid: pid_t
                if let tab {
                    guard let expectedPID, expectedPID == LimpetTabs.runningApp?.processIdentifier else { throw CocoaError(.userCancelled) }
                    pid = expectedPID
                    guard try await LimpetTabs.request("focus", id: tab.id, pid: pid).ok else { throw CocoaError(.userCancelled) }
                } else {
                    if let running = LimpetTabs.runningApp { pid = running.processIdentifier }
                    else { pid = try await LimpetTabs.open().processIdentifier }
                    for _ in 0..<40 {
                        if FileManager.default.fileExists(atPath: LimpetTabs.socketURL(pid: pid).path) { break }
                        try await Task.sleep(nanoseconds: 150_000_000)
                    }
                    guard try await LimpetTabs.request("codex", pid: pid).ok else { throw CocoaError(.fileReadUnknown) }
                }
                SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
            } catch {
                self.error = tab == nil ? String(localized: "Couldn’t start Codex in the DockDoor project.") : String(localized: "This Limpet tab is no longer available.")
                await refresh()
            }
        }
    }

    private func resize() {
        SharedPreviewWindowCoordinator.activeInstance?.windowSwitcherCoordinator.onFrameRefreshNeeded?()
    }
}
