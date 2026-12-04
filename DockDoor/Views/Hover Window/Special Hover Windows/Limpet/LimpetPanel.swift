import SwiftUI

/// One Limpet tab as the Dock panel shows it. Limpet builds from before the
/// richer bridge only send id, title, subtitle and status.
struct LimpetTab: Decodable, Equatable, Identifiable {
    let id: Int
    let title: String
    let subtitle: String
    let status: String
    var agent: String?
    var label: String?
    var folder: String?
    var state: String?
    var since: Double?
    var preview: [String]?
    var selected: Bool?
    var front: Bool?
    var window: Int?

    enum Group: Int, CaseIterable { case needsYou, working, other }

    var group: Group {
        switch state {
        case "input", "turn": return .needsYou
        case "working": return .working
        default: return .other
        }
    }
}

/// The panel's content, free of DockDoor's hover-window plumbing so it can be
/// rendered on its own.
struct LimpetPanelContent: View {
    let tabs: [LimpetTab]
    /// Limpet's clock when it answered, in milliseconds; ages are measured against it.
    let now: Double
    let running: Bool
    let legacy: Bool
    let busy: Bool
    let launcherFolder: String
    let error: String?
    var onSelect: (LimpetTab) -> Void = { _ in }
    var onNew: (String?) -> Void = { _ in }
    var onOpen: () -> Void = {}

    @State private var hovered: Int?
    @State private var hoveredLauncher: String?

    private var grouped: [(LimpetTab.Group, [LimpetTab])] {
        LimpetTab.Group.allCases.compactMap { group in
            let rows = tabs.filter { $0.group == group }
            return rows.isEmpty ? nil : (group, rows)
        }
    }

    private var summary: String {
        guard running else { return String(localized: "Not running") }
        let needs = tabs.filter { $0.group == .needsYou }.count
        let working = tabs.filter { $0.group == .working }.count
        var parts: [String] = []
        if needs > 0 { parts.append(String(localized: "\(needs) need you")) }
        if working > 0 { parts.append(String(localized: "\(working) working")) }
        parts.append(tabs.count == 1 ? String(localized: "1 tab") : String(localized: "\(tabs.count) tabs"))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if !tabs.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(grouped, id: \.0) { group, rows in
                            if grouped.count > 1 { sectionTitle(group) }
                            ForEach(rows) { row($0) }
                        }
                    }
                }
                .frame(height: listHeight)
            } else if running {
                Text("No open tabs").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 10)
            }
            if legacy {
                Label("Quit and reopen Limpet for live status", systemImage: "arrow.clockwise")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            Divider().padding(.horizontal, 2)
            launchers
            if let error {
                Text(verbatim: error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
        .padding(10)
        .frame(width: 348)
    }

    private var listHeight: CGFloat {
        let headers = grouped.count > 1 ? CGFloat(grouped.count) * 22 : 0
        let rows = tabs.reduce(CGFloat(0)) { $0 + rowHeight($1) + 2 }
        return min(rows + headers, 440)
    }

    private func rowHeight(_ tab: LimpetTab) -> CGFloat {
        previewLines(tab).isEmpty ? 48 : 64
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 9) {
            LimpetAppIcon().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Limpet").font(.headline)
                Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onOpen) {
                Image(systemName: "arrow.up.forward.app").frame(width: 22, height: 24)
            }
            .buttonStyle(.borderless)
            .help(Text("Open Limpet"))
            .accessibilityLabel(Text("Open Limpet"))
        }
        .padding(.horizontal, 4)
    }

    private func sectionTitle(_ group: LimpetTab.Group) -> some View {
        let text: LocalizedStringKey = switch group {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .other: "Other tabs"
        }
        return Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.leading, 8).frame(height: 22, alignment: .bottomLeading)
    }

    // MARK: rows

    private func row(_ tab: LimpetTab) -> some View {
        let isHovered = hovered == tab.id
        let preview = previewLines(tab)
        return Button { onSelect(tab) } label: {
            HStack(alignment: .top, spacing: 9) {
                AgentBadge(agent: tab.agent ?? ["Codex": "codex", "Claude Code": "claude", "SSH": "ssh"][tab.subtitle] ?? "shell", dimmed: tab.state == "exited")
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: tab.title).font(.system(size: 13, weight: .semibold))
                            .lineLimit(1).truncationMode(.tail)
                        if tab.front == true {
                            Image(systemName: "eye").font(.system(size: 9)).foregroundStyle(.tertiary)
                                .help(Text("In front"))
                        }
                        Spacer(minLength: 4)
                        StatusTag(tab: tab, now: now)
                    }
                    Text(verbatim: meta(tab)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    if let first = preview.first {
                        Text(verbatim: isHovered ? preview.joined(separator: "\n") : first)
                            .font(.system(size: 11)).foregroundStyle(.secondary.opacity(0.85))
                            .lineLimit(isHovered ? 3 : 1).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: rowHeight(tab), alignment: .topLeading)
            .background(rowBackground(tab, hovered: isHovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) {
                if inside { hovered = tab.id } else if hovered == tab.id { hovered = nil }
            }
        }
        .accessibilityLabel(Text(verbatim: [tab.title, tab.label ?? tab.subtitle, tab.status].filter { !$0.isEmpty }.joined(separator: ", ")))
    }

    /// The status tag already says the tab is working, so a generic "Working…" line adds nothing.
    private func previewLines(_ tab: LimpetTab) -> [String] {
        (tab.preview ?? []).filter { !$0.hasPrefix("⋯ Working") }
    }

    private func meta(_ tab: LimpetTab) -> String {
        var parts = [tab.label ?? tab.subtitle]
        if let folder = tab.folder, !folder.isEmpty, folder != "~" {
            parts.append(folder.split(separator: "/").suffix(2).joined(separator: "/"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func rowBackground(_ tab: LimpetTab, hovered: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if tab.state == "input" {
            shape.fill(Color.orange.opacity(hovered ? 0.2 : 0.12))
        } else if tab.state == "turn" {
            shape.fill(Color.green.opacity(hovered ? 0.18 : 0.1))
        } else {
            shape.fill(Color.primary.opacity(hovered ? 0.09 : 0))
        }
    }

    // MARK: launchers

    private var launchers: some View {
        HStack(spacing: 6) {
            Text("New in \(Text(verbatim: launcherFolder).fontWeight(.medium))")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .padding(.leading, 4)
            Spacer(minLength: 4)
            launcher("claude", "Claude")
            launcher("codex", "Codex")
            launcher(nil, "Shell")
        }
    }

    private func launcher(_ agent: String?, _ title: String) -> some View {
        let key = agent ?? "shell"
        return Button { onNew(agent) } label: {
            HStack(spacing: 4) {
                AgentBadge(agent: key, size: 14)
                Text(verbatim: title).font(.caption.weight(.medium))
            }
            .padding(.horizontal, 7).frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(hoveredLauncher == key ? 0.14 : 0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy || legacy)
        .opacity(legacy ? 0.5 : 1)
        .onHover { hoveredLauncher = $0 ? key : (hoveredLauncher == key ? nil : hoveredLauncher) }
        .help(Text("Start \(title) in \(launcherFolder)"))
    }
}

/// A coloured tile that tells agents apart at a glance.
struct AgentBadge: View {
    let agent: String
    var size: CGFloat = 26
    var dimmed = false

    private var style: (String, Color) {
        switch agent {
        case "claude": return ("sparkle", Color(red: 0.85, green: 0.47, blue: 0.34))
        case "codex": return ("hexagon", Color(red: 0.35, green: 0.42, blue: 0.95))
        case "gemini": return ("diamond", Color(red: 0.26, green: 0.6, blue: 0.95))
        case "opencode": return ("curlybraces", Color(red: 0.6, green: 0.45, blue: 0.9))
        case "copilot": return ("airplane", Color(red: 0.4, green: 0.4, blue: 0.45))
        case "ssh": return ("network", Color(red: 0.2, green: 0.65, blue: 0.6))
        default: return ("terminal", Color.gray)
        }
    }

    var body: some View {
        let (symbol, color) = style
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(color.opacity(dimmed ? 0.3 : 1).gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

/// Right-hand status: what needs doing, or how long the tab has been quiet.
struct StatusTag: View {
    let tab: LimpetTab
    let now: Double

    private var age: String? {
        guard let since = tab.since, since > 0, now > since else { return nil }
        let s = Int((now - since) / 1000)
        if s < 60 { return s < 5 ? String(localized: "now") : "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    var body: some View {
        switch tab.state {
        case "input":
            pill(String(localized: "Needs input"), .orange)
        case "turn":
            pill(String(localized: "Your turn"), .green)
        case "working":
            HStack(spacing: 4) {
                PulsingDot(color: .blue)
                Text(verbatim: [String(localized: "Working"), age].compactMap { $0 }.joined(separator: " "))
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize()
        case "exited":
            Text("Exited").font(.caption).foregroundStyle(.tertiary).fixedSize()
        case nil:
            // An older Limpet only knows whether a tab is selected.
            Text(verbatim: tab.status).font(.caption).foregroundStyle(.tertiary).fixedSize()
        default:
            if let age { Text(verbatim: age).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).fixedSize() }
        }
    }

    private func pill(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Text(verbatim: text).font(.caption2.weight(.semibold))
            if let age { Text(verbatim: age).font(.caption2.monospacedDigit()).opacity(0.75) }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.22)))
        .fixedSize()
    }
}

struct PulsingDot: View {
    let color: Color
    @State private var on = false

    var body: some View {
        Circle().fill(color).frame(width: 6, height: 6)
            .opacity(on ? 1 : 0.35)
            .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { on = true } }
    }
}

struct LimpetAppIcon: View {
    private static let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.samuelwbarber.limpet")
        .map { NSWorkspace.shared.icon(forFile: $0.path) }

    var body: some View {
        if let icon = Self.icon {
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            AgentBadge(agent: "shell", size: 26)
        }
    }
}
