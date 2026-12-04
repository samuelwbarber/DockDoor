import AppKit
import SwiftUI
import SystemConfiguration

actor ProtonVPNClient {
    static let bundleID = "ch.protonvpn.mac"
    static let shared = ProtonVPNClient()

    struct Status: Equatable {
        var connection: SCNetworkConnectionStatus = .invalid
        var country: String?
        var server: String?

        var flag: String? {
            guard connection == .connected, let country else { return nil }
            let regions = Locale.Region.isoRegions
            let serverCode = server.map { String($0.prefix(2)) }
            // Proton uses UK in server names. Regional indicator flags use GB.
            let code = serverCode == "UK" ? "GB" : serverCode
            let english = Locale(identifier: "en")
            guard let region = regions.first(where: { $0.identifier == code }) ?? regions.first(where: {
                $0.identifier == country || Locale.current.localizedString(forRegionCode: $0.identifier) == country ||
                    english.localizedString(forRegionCode: $0.identifier) == country
            }) else { return nil }
            let letters = region.identifier.utf8
            guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0) }) else { return nil }
            return letters.map { String(UnicodeScalar(0x1F1E6 + Int($0) - 65)!) }.joined()
        }
    }

    enum Action {
        case connect, disconnect, country(String)
    }

    private let network = SCDynamicStoreCreate(nil, "DockDoor Proton VPN status" as CFString, nil, nil)
    private var lastEndpoint: String?
    private var lastStatus = Status()

    private var applicationURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) }
    private lazy var strings = applicationURL.flatMap { Bundle(url: $0.appendingPathComponent("Contents/Resources/Strings_Strings.bundle")) }
    private lazy var connectTitle = strings?.localizedString(forKey: "_quick_connect", value: "Quick Connect", table: nil) ?? "Quick Connect"
    private lazy var disconnectTitle = strings?.localizedString(forKey: "_disconnect", value: "Disconnect", table: nil) ?? "Disconnect"

    private func networkState() -> (SCNetworkConnectionStatus, String?) {
        guard let network else { return (.invalid, nil) }
        let interfaces = SCDynamicStoreCopyMultiple(network, nil, ["Setup:/Network/Service/[^/]+/Interface"] as CFArray) as? [String: [String: Any]] ?? [:]
        var status = SCNetworkConnectionStatus.disconnected
        for (key, settings) in interfaces where settings["SubType"] as? String == Self.bundleID {
            guard let service = key.split(separator: "/").dropLast().last,
                  let connection = SCNetworkConnectionCreateWithServiceID(nil, String(service) as CFString, nil, nil) else { continue }
            let state = SCNetworkConnectionGetStatus(connection)
            if state == .connected {
                let setup = SCDynamicStoreCopyValue(network, "Setup:/Network/Service/\(service)/VPN" as CFString) as? [String: Any]
                return (state, setup?["RemoteAddress"] as? String)
            }
            if state != .disconnected { status = state }
        }
        return (status, nil)
    }

    private func header(in window: AXUIElement) -> AXUIElement? {
        (try? window.children())?.first { (try? $0.attribute(kAXIdentifierAttribute, String.self)) == "headerLabel" }
    }

    private func mainWindow() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first,
              !AXResponsiveness.isUnresponsive(app.processIdentifier) else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        return (try? root.windows())?.first { header(in: $0) != nil }
    }

    private func connectionButton(in window: AXUIElement, title: String) -> AXUIElement? {
        (try? window.children())?.first { (try? $0.title()) == title && (try? $0.role()) == kAXButtonRole }
    }

    func status() -> Status {
        let (connection, endpoint) = networkState()
        var status = Status(connection: connection)
        if connection == .connected {
            if let endpoint, endpoint == lastEndpoint { status = lastStatus }
            if let window = mainWindow(), connectionButton(in: window, title: disconnectTitle) != nil,
               let header = header(in: window), let label = try? header.attribute(kAXValueAttribute, String.self) {
                if let range = label.range(of: #"\s+[A-Z]{2}[A-Z0-9-]*#\d+\s*$"#, options: .regularExpression) {
                    status.country = String(label[..<range.lowerBound])
                    status.server = label[range].trimmingCharacters(in: .whitespaces)
                } else if label.contains("\u{fffc}") {
                    // Proton separates Secure Core's entry and exit countries with image attachments.
                    status.country = label.components(separatedBy: "\u{fffc}").last?.trimmingCharacters(in: .whitespaces)
                    status.server = nil
                }
            }
        }
        lastStatus = status
        lastEndpoint = endpoint
        return status
    }

    func openApp() async throws {
        guard let applicationURL else { throw CocoaError(.fileNoSuchFile) }
        _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func actionWindow() async throws -> AXUIElement {
        if let window = mainWindow() { return window }
        try await openApp()
        for _ in 0..<25 {
            try await Task.sleep(nanoseconds: 160_000_000)
            if let window = mainWindow() { return window }
        }
        throw ControlError.unavailable
    }

    enum ControlError: LocalizedError {
        case unavailable
        var errorDescription: String? { String(localized: "Open Proton VPN to finish this connection.", comment: "VPN connection control unavailable") }
    }

    private func press(_ element: AXUIElement?) throws {
        guard let element, (try? element.attribute(kAXEnabledAttribute, Bool.self)) != false,
              AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { throw ControlError.unavailable }
    }

    private func find(in element: AXUIElement, depth: Int = 0, matching: (AXUIElement) -> Bool) -> AXUIElement? {
        if matching(element) { return element }
        guard depth < 8 else { return nil }
        for child in (try? element.children()) ?? [] {
            if let found = find(in: child, depth: depth + 1, matching: matching) { return found }
        }
        return nil
    }

    private func searchField(in window: AXUIElement) -> AXUIElement? {
        find(in: window) { (try? $0.attribute(kAXIdentifierAttribute, String.self)) == "SearchTextField" }
    }

    private func countryButton(_ country: String, in window: AXUIElement) -> AXUIElement? {
        find(in: window) {
            guard (try? $0.role()) == kAXButtonRole,
                  let label = try? $0.attribute(kAXDescriptionAttribute, String.self) else { return false }
            return label == country
        }
    }

    private func connect(to country: String, in window: AXUIElement) async throws {
        if let button = countryButton(country, in: window) {
            try press(button)
            return
        }
        if searchField(in: window) == nil {
            try press(find(in: window) { (try? $0.attribute(kAXIdentifierAttribute, String.self)) == "CountriesButton" })
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let search = searchField(in: window),
              let previous = try? search.attribute(kAXValueAttribute, String.self) else { throw ControlError.unavailable }
        try search.setAttribute(kAXValueAttribute, country)
        defer {
            if (try? search.attribute(kAXValueAttribute, String.self)) == country {
                try? search.setAttribute(kAXValueAttribute, previous)
            }
        }
        for _ in 0..<16 {
            try await Task.sleep(nanoseconds: 150_000_000)
            guard (try? search.attribute(kAXValueAttribute, String.self)) == country else { break }
            if let button = countryButton(country, in: window) {
                try press(button)
                return
            }
        }
        throw ControlError.unavailable
    }

    func perform(_ action: Action) async throws {
        let window = try await actionWindow()
        switch action {
        case .connect: try press(connectionButton(in: window, title: connectTitle))
        case .disconnect: try press(connectionButton(in: window, title: disconnectTitle))
        case let .country(country): try await connect(to: country, in: window)
        }
    }
}

@MainActor
final class ProtonVPNConnections: ObservableObject {
    static let shared = ProtonVPNConnections()
    private static let historyKey = "protonVPNRecentCountries"
    @Published private(set) var status = ProtonVPNClient.Status()
    @Published private(set) var recent = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    @Published private(set) var busy = false
    @Published var error: String?
    private var store: SCDynamicStore?
    private var update: Task<Void, Never>?

    func start() {
        guard store == nil else { return }
        store = SCDynamicStoreCreate(nil, "DockDoor Proton VPN changes" as CFString, { _, _, _ in
            Task { @MainActor in ProtonVPNConnections.shared.networkChanged() }
        }, nil)
        if let store {
            let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
            let patterns = ["State:/Network/Service/[^/]+/(IPv4|IPv6|VPN)", "Setup:/Network/Service/[^/]+/VPN"]
            SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)
            SCDynamicStoreSetDispatchQueue(store, .main)
        }
        networkChanged()
    }

    private func networkChanged() {
        update?.cancel()
        update = Task {
            // Proton updates its window after macOS publishes the tunnel change.
            for delay: UInt64 in [350_000_000, 1_500_000_000] {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                await refresh()
            }
        }
    }

    func refresh() async {
        let next = await ProtonVPNClient.shared.status()
        guard !Task.isCancelled else { return }
        if next != status { status = next }
        if let name = next.country, !name.isEmpty, recent.first != name {
            recent = Array(([name] + recent.filter { $0 != name }).prefix(5))
            UserDefaults.standard.set(recent, forKey: Self.historyKey)
        }
    }

    func perform(_ action: ProtonVPNClient.Action) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await ProtonVPNClient.shared.perform(action) }
            catch { self.error = error.localizedDescription }
            await refresh()
        }
    }
}

struct ProtonVPNControls: View {
    let appName: String
    let screen: NSScreen
    let dockPosition: DockPosition
    let dockItem: AXUIElement
    @ObservedObject private var model = ProtonVPNConnections.shared
    @State private var hoveredCountry: String?

    private var connected: Bool { model.status.connection == .connected }
    private var transitioning: Bool { model.status.connection == .connecting || model.status.connection == .disconnecting }
    private var stateTitle: LocalizedStringKey {
        switch model.status.connection {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .disconnecting: "Disconnecting…"
        case .disconnected: "Disconnected"
        default: "Status unavailable"
        }
    }

    var body: some View {
        BaseHoverContainer(bestGuessMonitor: screen, content: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle().fill(connected ? Color.green : .secondary).frame(width: 7, height: 7)
                    Text(stateTitle).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task {
                            do { try await ProtonVPNClient.shared.openApp() }
                            catch { model.error = error.localizedDescription }
                        }
                    } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Open Proton VPN"))
                    .help(Text("Open Proton VPN"))
                }
                if let country = model.status.country {
                    HStack(alignment: .firstTextBaseline) {
                        HStack(spacing: 6) {
                            if let flag = model.status.flag {
                                Text(verbatim: flag).font(.system(size: 18)).accessibilityHidden(true)
                            }
                            Text(verbatim: country).font(.headline)
                        }
                        Spacer()
                        if let server = model.status.server { Text(verbatim: server).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Button { model.perform(connected ? .disconnect : .connect) } label: {
                    Text(connected ? LocalizedStringKey("Disconnect") : LocalizedStringKey("Quick Connect"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.busy || transitioning)
                if !model.recent.isEmpty {
                    Divider()
                    Text("Recents").font(.caption).foregroundStyle(.secondary)
                    VStack(spacing: 1) {
                        ForEach(model.recent, id: \.self) { country in
                            Button { model.perform(.country(country)) } label: {
                                HStack {
                                    Text(verbatim: country)
                                    Spacer()
                                    if model.status.country == country { Image(systemName: "checkmark").font(.caption) }
                                }
                                .padding(.horizontal, 6).frame(height: 25)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hoveredCountry == country ? 0.1 : 0)))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.busy || transitioning || model.status.country == country)
                            .onHover { hovered in hoveredCountry = hovered ? country : nil }
                            .accessibilityLabel(Text("Connect to \(country)"))
                        }
                    }
                }
                if let error = model.error { Text(verbatim: error).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .frame(width: 216)
            .overlay {
                WindowDismissalContainer(appName: appName, bestGuessMonitor: screen, dockPosition: dockPosition,
                                         dockItemElement: dockItem, minimizeAllWindowsCallback: { _ in })
                    .allowsHitTesting(false)
            }
        }, isWidget: true, backgroundAppearance: .resolve())
        .task {
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
            }
        }
        .onChange(of: model.recent) { _ in refreshSize() }
        .onChange(of: model.status.country) { _ in refreshSize() }
        .onChange(of: model.error) { _ in refreshSize() }
    }

    private func refreshSize() {
        SharedPreviewWindowCoordinator.activeInstance?.windowSwitcherCoordinator.onFrameRefreshNeeded?()
    }
}
