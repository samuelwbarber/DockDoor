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
            return Self.flag(for: country, server: server)
        }

        static func flag(for country: String, server: String? = nil) -> String? {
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

    enum Action: Equatable {
        case connect, disconnect, country(String)

        func isConfirmed(by status: Status) -> Bool {
            switch self {
            case .connect: return status.connection == .connected
            case .disconnect: return status.connection == .disconnected
            case let .country(name): return status.connection == .connected && status.country == name
            }
        }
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

    func openApp(activate: Bool = true) async throws {
        guard let applicationURL else { throw CocoaError(.fileNoSuchFile) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
    }

    private func actionWindow() async throws -> AXUIElement {
        if let window = mainWindow() { return window }
        try await openApp(activate: false)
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
        case .connect, .disconnect:
            // Proton redraws this toggle's title only while its window is visible.
            let state = networkState().0
            guard (action == .connect && state == .disconnected) || (action == .disconnect && state == .connected) else { return }
            let toggle = connectionButton(in: window, title: connectTitle) ?? connectionButton(in: window, title: disconnectTitle)
            try press(toggle)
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
    @Published private(set) var pending: ProtonVPNClient.Action?
    private var requestGeneration = 0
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
        guard pending == nil else { return }
        let generation = requestGeneration
        let next = await ProtonVPNClient.shared.status()
        guard !Task.isCancelled, pending == nil, generation == requestGeneration else { return }
        apply(next)
    }

    private func apply(_ next: ProtonVPNClient.Status) {
        if next != status { status = next }
        if let name = next.country, !name.isEmpty, recent.first != name {
            recent = Array(([name] + recent.filter { $0 != name }).prefix(5))
            UserDefaults.standard.set(recent, forKey: Self.historyKey)
        }
    }

    func perform(_ action: ProtonVPNClient.Action) {
        guard pending == nil, !action.isConfirmed(by: status) else { return }
        requestGeneration += 1
        pending = action
        error = nil
        Task {
            defer { pending = nil }
            do {
                try await ProtonVPNClient.shared.perform(action)
                let deadline = ContinuousClock.now + .seconds(40)
                while true {
                    let next = await ProtonVPNClient.shared.status()
                    if action.isConfirmed(by: next) {
                        apply(next)
                        return
                    }
                    if ContinuousClock.now >= deadline {
                        apply(next)
                        error = String(localized: "Proton VPN hasn’t confirmed the change yet.", comment: "VPN connection change timed out")
                        return
                    }
                    try await Task.sleep(nanoseconds: 350_000_000)
                }
            } catch {
                apply(await ProtonVPNClient.shared.status())
                self.error = error.localizedDescription
            }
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

    @State private var sessionOrder: [String] = []

    private var countries: [String] {
        sessionOrder.filter(model.recent.contains) + model.recent.filter { !sessionOrder.contains($0) }
    }

    private var country: String? {
        if case let .country(name) = model.pending { return name }
        return model.status.country
    }

    private var connection: SCNetworkConnectionStatus {
        switch model.pending {
        case .disconnect: return .disconnecting
        case .connect, .country: return .connecting
        case nil: return model.status.connection
        }
    }

    private var changing: Bool { connection == .connecting || connection == .disconnecting }
    private var statusText: LocalizedStringKey {
        switch connection {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnecting: return "Disconnecting…"
        case .disconnected: return "Disconnected"
        default: return "Status unavailable"
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Group {
                if let country, let flag = (country == model.status.country ? model.status.flag : nil) ?? ProtonVPNClient.Status.flag(for: country) {
                    Text(verbatim: flag).font(.system(size: 26))
                } else {
                    Image(systemName: "shield").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: country ?? appName).font(.headline).lineLimit(1)
                HStack(spacing: 5) {
                    if changing {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                    } else {
                        Circle().fill(connection == .connected ? Color.green : .secondary)
                            .frame(width: 6, height: 6).accessibilityHidden(true)
                    }
                    Text(statusText)
                    if connection == .connected, let server = model.status.server {
                        Text(verbatim: "· " + server)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: openProton) {
                Image(systemName: "arrow.up.forward.app").frame(width: 22, height: 24)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Open Proton VPN"))
            .help(Text("Open Proton VPN"))
        }
    }

    private func recentRow(_ name: String) -> some View {
        let selected = connection == .connected && model.status.country == name
        let pending = model.pending == .country(name)
        return Button { model.perform(.country(name)) } label: {
            HStack(spacing: 9) {
                if let flag = ProtonVPNClient.Status.flag(for: name) {
                    Text(verbatim: flag).accessibilityHidden(true)
                } else {
                    Image(systemName: "globe").accessibilityHidden(true)
                }
                Text(verbatim: name).lineLimit(1)
                Spacer()
                if pending {
                    ProgressView().controlSize(.small)
                } else if selected {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(
                pending ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hoveredCountry == name && !changing ? 0.08 : 0)
            ))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!changing && !selected)
        .disabled(changing || selected)
        .onHover { inside in
            if inside { hoveredCountry = name } else if hoveredCountry == name { hoveredCountry = nil }
        }
        .accessibilityLabel(Text("Connect to \(name)"))
        .accessibilityValue(pending ? Text("Connecting…") : selected ? Text("Connected") : Text(""))
    }

    var body: some View {
        BaseHoverContainer(bestGuessMonitor: screen, content: {
            VStack(alignment: .leading, spacing: 9) {
                header
                Button { model.perform(model.status.connection == .connected ? .disconnect : .connect) } label: {
                    Group {
                        if model.status.connection == .connected {
                            Label("Disconnect", systemImage: "power")
                        } else {
                            Label("Quick Connect", systemImage: "bolt.fill")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .allowsHitTesting(!changing)
                .disabled(changing)
                if !countries.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recents").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.leading, 8)
                        ForEach(countries, id: \.self) { recentRow($0) }
                    }
                }
                if let error = model.error { Text(verbatim: error).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .frame(width: 244)
            .overlay {
                WindowDismissalContainer(appName: appName, bestGuessMonitor: screen, dockPosition: dockPosition,
                                         dockItemElement: dockItem, minimizeAllWindowsCallback: { _ in })
                    .allowsHitTesting(false)
            }
        }, isWidget: true, backgroundAppearance: .resolve())
        .contentShape(Rectangle())
        .onTapGesture(perform: openProton)
        .onAppear { sessionOrder = model.recent }
        .task {
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
            }
        }
        .onChange(of: model.recent) { _ in
            sessionOrder = countries
            refreshSize()
        }
        .onChange(of: model.error) { _ in refreshSize() }
    }

    private func openProton() {
        SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
        Task {
            do { try await ProtonVPNClient.shared.openApp() }
            catch { model.error = error.localizedDescription }
        }
    }

    private func refreshSize() {
        SharedPreviewWindowCoordinator.activeInstance?.windowSwitcherCoordinator.onFrameRefreshNeeded?()
    }
}
