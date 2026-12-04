import AppKit
import ImageIO
import SwiftUI

struct ChromeProfile: Identifiable, Codable, Equatable {
    static let bundleID = "com.google.Chrome"
    let id: String
    let name: String
    let avatarData: Data?
    private static let savedProfilesKey = "chromeLauncherProfiles"

    private struct LocalState: Decodable {
        let profile: ProfileList

        struct ProfileList: Decodable {
            let info_cache: [String: Entry]
            let profiles_order: [String]?
        }

        struct Entry: Decodable {
            let name: String
            let gaia_picture_file_name: String?
            let is_omitted_from_profile_list: Bool?
        }
    }

    private static let catalogURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome/Local State")

    static func installed() -> [ChromeProfile] {
        let saved = UserDefaults.standard.data(forKey: savedProfilesKey)
            .flatMap { try? JSONDecoder().decode([ChromeProfile].self, from: $0) } ?? []
        guard let current = try? readCatalog(at: catalogURL, saved: saved) else { return saved }
        if current != saved { try? save(current) }
        return current
    }

    private static func save(_ profiles: [ChromeProfile]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(profiles), forKey: savedProfilesKey)
    }

    @MainActor static func importCatalog() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Chrome profiles", comment: "Profile chooser title")
        panel.message = String(localized: "Choose the Chrome folder to load your profiles and their pictures.", comment: "Profile chooser instructions")
        panel.directoryURL = catalogURL.deletingLastPathComponent()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try save(readCatalog(at: url.appendingPathComponent("Local State"), saved: []))
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private static func readCatalog(at url: URL, saved: [ChromeProfile]) throws -> [ChromeProfile] {
        let data = try Data(contentsOf: url)
        let list = try JSONDecoder().decode(LocalState.self, from: data).profile
        let order = list.profiles_order ?? []
        return list.info_cache.compactMap { id, entry -> ChromeProfile? in
            guard !id.isEmpty, id != ".", id != "..", !id.contains("/"),
                  id != "System Profile", id != "Guest Profile", entry.is_omitted_from_profile_list != true else { return nil }
            var avatarData: Data?
            if let file = entry.gaia_picture_file_name, !file.isEmpty, file != ".", file != "..", !file.contains("/") {
                let imageURL = url.deletingLastPathComponent().appendingPathComponent(id).appendingPathComponent(file)
                avatarData = thumbnail(at: imageURL) ?? saved.first(where: { $0.id == id })?.avatarData
            }
            return ChromeProfile(id: id, name: entry.name.isEmpty ? id : entry.name, avatarData: avatarData)
        }.sorted { lhs, rhs in
            let left = order.firstIndex(of: lhs.id) ?? Int.max
            let right = order.firstIndex(of: rhs.id) ?? Int.max
            if left != right { return left < right }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
    }

    private static func thumbnail(at url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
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
        return label
    }
}

extension WindowUtil {
    @MainActor static func openChromeWindow(profile: ChromeProfile) async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ChromeProfile.bundleID),
              let executable = Bundle(url: url)?.executableURL else { throw CocoaError(.fileNoSuchFile) }
        let arguments = ["--profile-directory=" + profile.id, "--new-window", "chrome://newtab/"]
        if NSRunningApplication.runningApplications(withBundleIdentifier: ChromeProfile.bundleID).isEmpty {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = arguments
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return
        }

        // A running Chrome accepts profile arguments through its executable.
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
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
            if profiles.isEmpty {
                Button("Choose Chrome folder…", action: ChromeProfile.importCatalog)
                    .buttonStyle(.borderless)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(profiles) { profile in
                        ChromeProfileButton(profile: profile) {
                            Task { @MainActor in
                                do {
                                    try await WindowUtil.openChromeWindow(profile: profile)
                                    SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
                                } catch {
                                    launchError = error.localizedDescription
                                }
                            }
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(max(0, profiles.count * (ChromeProfileButton.height + 2) - 2)), maxHeight))
            if let launchError { Text(verbatim: launchError).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(width: 155, alignment: .leading)
        .padding(10)
    }
}

private struct ChromeProfileButton: View {
    static let height = 28
    let profile: ChromeProfile
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Group {
                    if let data = profile.avatarData, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                    }
                }
                .frame(width: 20, height: 20)
                .clipShape(Circle())
                .accessibilityHidden(true)
                Text(verbatim: profile.name).lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: CGFloat(Self.height))
            .contentShape(Rectangle())
        }
        .buttonStyle(ProfileButtonStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text("New window in \(profile.name)", comment: "Open Chrome window using named profile"))
        .help(Text(verbatim: profile.name))
    }

    private struct ProfileButtonStyle: ButtonStyle {
        let isHovered: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : (isHovered ? 0.10 : 0)))
            }
        }
    }
}
