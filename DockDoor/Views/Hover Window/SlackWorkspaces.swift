import AppKit
import SwiftUI

struct SlackWorkspace: Identifiable, Decodable {
    static let bundleID = "com.tinyspeck.slackmacgap"
    let id: String
    let name: String
    let order: Int?
    let icon: [String: String]?

    private struct Catalog: Decodable {
        let workspaces: [String: SlackWorkspace]
    }

    static func installed() -> [SlackWorkspace] {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let locations = ["Application Support", "Containers/\(bundleID)/Data/Library/Application Support"]
        for location in locations {
            let url = library.appendingPathComponent(location + "/Slack/storage/root-state.json")
            guard let data = try? Data(contentsOf: url),
                  let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { continue }
            return catalog.workspaces.values.sorted {
                if $0.order != $1.order { return ($0.order ?? Int.max) < ($1.order ?? Int.max) }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        return []
    }

    var iconURL: URL? {
        guard let value = icon?["image_68"] ?? icon?["image_88"],
              let url = URL(string: value), url.scheme == "https" else { return nil }
        return url
    }

    var launchURL: URL? {
        var url = URLComponents()
        url.scheme = "slack"
        url.host = "open"
        url.queryItems = [URLQueryItem(name: "team", value: id)]
        return url.url
    }
}

struct SlackWorkspaceLauncher: View {
    let workspaces: [SlackWorkspace]
    let maxHeight: CGFloat
    @State private var hoveredID: String?
    @State private var failedToOpen = false

    static func previewSize(configured: CGSize, available: CGSize) -> CGSize {
        CGSize(width: max(configured.width, min(344, available.width * 0.65)),
               height: max(configured.height, min(200, available.height * 0.45)))
    }

    private let iconSize: CGFloat = 36
    private let spacing: CGFloat = 10

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: spacing) {
                ForEach(workspaces) { workspace in
                    Button {
                        guard let url = workspace.launchURL, NSWorkspace.shared.open(url) else {
                            failedToOpen = true
                            return
                        }
                        SharedPreviewWindowCoordinator.activeInstance?.hideWindow()
                    } label: {
                        AsyncImage(url: workspace.iconURL) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                Text(verbatim: String(workspace.name.prefix(1)).uppercased())
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.quaternary)
                            }
                        }
                        .frame(width: iconSize, height: iconSize)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            if hoveredID == workspace.id {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(.primary, lineWidth: 2)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: workspace.name))
                    .accessibilityLabel(Text(verbatim: workspace.name))
                    .onHover { hovered in hoveredID = hovered ? workspace.id : nil }
                }
            }
        }
        .frame(width: iconSize, height: min(maxHeight, CGFloat(workspaces.count) * (iconSize + spacing) - spacing))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .alert(String(localized: "Couldn’t open Slack", comment: "Workspace launch error"), isPresented: $failedToOpen) {
            Button("OK", role: .cancel) {}
        }
    }
}
