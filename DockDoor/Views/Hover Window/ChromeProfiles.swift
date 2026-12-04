import AppKit
import SwiftUI

struct ChromeProfile: Identifiable {
    static let bundleID = "com.google.Chrome"
    let id: String
    let name: String
    let accountName: String?

    private struct LocalState: Decodable {
        let profile: ProfileList

        struct ProfileList: Decodable {
            let info_cache: [String: Entry]
            let profiles_order: [String]?
        }

        struct Entry: Decodable {
            let name: String
            let gaia_given_name: String?
            let is_omitted_from_profile_list: Bool?
        }
    }

    static func installed() -> [ChromeProfile] {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
              let list = try? JSONDecoder().decode(LocalState.self, from: data).profile else { return [] }

        let order = list.profiles_order ?? []
        return list.info_cache.compactMap { id, entry -> ChromeProfile? in
            guard !id.isEmpty, id != ".", id != "..", !id.contains("/"),
                  id != "System Profile", id != "Guest Profile", entry.is_omitted_from_profile_list != true else { return nil }
            return ChromeProfile(id: id, name: entry.name.isEmpty ? id : entry.name, accountName: entry.gaia_given_name)
        }.sorted { lhs, rhs in
            let left = order.firstIndex(of: lhs.id) ?? Int.max
            let right = order.firstIndex(of: rhs.id) ?? Int.max
            if left != right { return left < right }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
    }

    static func windowLabel(title: String?, profiles: [ChromeProfile]) -> String? {
        guard let title, let marker = title.range(of: "Google Chrome", options: .backwards) else { return nil }
        let suffix = title[marker.upperBound...]
        guard let separator = [" – ", " — ", " - "].first(where: { suffix.hasPrefix($0) }) else { return nil }
        let label = String(suffix.dropFirst(separator.count))
        guard !label.isEmpty else { return nil }
        if let match = profiles.first(where: { $0.name == label }) { return match.name }
        // Chrome disambiguates accounts sharing a first name as “Account (local profile)”.
        if let match = profiles.first(where: { label.hasSuffix(" (" + $0.name + ")") }) { return match.name }
        let matches = profiles.filter { $0.accountName == label }
        return matches.count == 1 ? matches[0].name : label
    }
}

extension WindowUtil {
    static func openChromeWindow(profile: ChromeProfile) throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ChromeProfile.bundleID),
              let executable = Bundle(url: url)?.executableURL else { throw CocoaError(.fileNoSuchFile) }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--profile-directory=" + profile.id, "--new-window", "chrome://newtab/"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

struct ChromeProfileLauncher: View {
    let profiles: [ChromeProfile]
    let maxHeight: CGFloat
    @State private var launchError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("New Chrome window", comment: "Heading for Chrome profile launch buttons")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(profiles) { profile in
                        Button {
                            do {
                                try WindowUtil.openChromeWindow(profile: profile)
                                SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
                            } catch {
                                launchError = error.localizedDescription
                            }
                        } label: {
                            HStack {
                                Text(verbatim: profile.name)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "plus")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 6)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("New window in \(profile.name)", comment: "Open Chrome window using named profile"))
                        .help(Text(verbatim: profile.name))
                    }
                }
            }
            .frame(height: min(CGFloat(profiles.count * 26 - 2), maxHeight))
            if let launchError { Text(verbatim: launchError).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(width: 155)
        .padding(10)
    }
}
