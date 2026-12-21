import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct InspectorImagePreview: View {
    let path: String
    let directory: String?
    var caption: String? = nil
    var inline = false
    var showsCaption = true
    @MainActor static var renderedInlineImage: ((URL, Bool) -> Void)?
    var openDocument: @MainActor (URL) async throws -> Void = { url in
        _ = try await InspectorImagePreview.openInPreview(url)
    }

    @Environment(\.colorScheme) private var scheme
    @State private var thumbnail: CGImage?
    @State private var loading = true
    @State private var openError: String?

    var body: some View {
        let url = Self.fileURL(path, directory: directory)
        VStack(alignment: .leading, spacing: 8) {
            if let thumbnail, let url {
                Button { showOriginal(url) } label: {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: inline ? CGFloat(thumbnail.width) : .infinity,
                               maxHeight: inline ? nil : 220, alignment: inline ? .leading : .center)
                        .background(.quaternary.opacity(inline ? 0 : 0.35), in: RoundedRectangle(cornerRadius: 8))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sessionControlHover()
                .help("Open in Preview")
                .accessibilityLabel("Open \(caption ?? url.lastPathComponent) in Preview")
            } else if loading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading image")
            } else {
                Label("Image unavailable", systemImage: "photo")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if inline {
                HStack(alignment: .firstTextBaseline) {
                    if showsCaption || (!loading && thumbnail == nil) {
                        Text(verbatim: caption ?? path).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let url, thumbnail != nil {
                        Spacer(minLength: 8)
                        Button("Open original", systemImage: "arrow.up.right.square") { showOriginal(url) }
                            .buttonStyle(.plain).foregroundStyle(Theme.LiveActivity.accent(scheme)).font(Theme.LiveActivity.metadata)
                            .fixedSize()
                    }
                }
            } else {
                Text(caption ?? path).font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let openError {
                Text(openError).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            thumbnail = nil
            openError = nil
            loading = true
            guard let url else { loading = false; return }
            let limit = inline ? 2048 : 640
            let load = Task.detached(priority: .utility) { Self.loadThumbnail(url, limit: limit) }
            let result = await withTaskCancellationHandler {
                await load.value
            } onCancel: {
                load.cancel()
            }
            guard !Task.isCancelled else { return }
            thumbnail = result
            loading = false
            if inline { Self.renderedInlineImage?(url, result != nil) }
        }
    }

    private func showOriginal(_ url: URL) {
        openError = nil
        Task {
            do { try await openDocument(url) }
            catch { openError = error.localizedDescription }
        }
    }

    nonisolated static func fileURL(_ path: String, directory: String?) -> URL? {
        guard !path.isEmpty else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        if (expanded as NSString).isAbsolutePath {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        guard let directory, (directory as NSString).isAbsolutePath else { return nil }
        return URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent(expanded).standardizedFileURL
    }

    nonisolated private static func loadThumbnail(_ url: URL, limit: Int) -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    nonisolated static func localLink(_ url: URL, directory: String?) -> URL? {
        guard url.scheme == nil || url.isFileURL, url.host?.isEmpty != false,
              !url.path.isEmpty else { return nil }
        return fileURL(url.path, directory: directory)
    }

    @MainActor
    static func openLink(_ url: URL, directory: String?, open: (URL) -> Void) {
        guard let file = localLink(url, directory: directory) else {
            if url.scheme != nil { open(url) }
            return
        }
        guard UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else {
            open(file)
            return
        }
        Task {
            do { _ = try await openInPreview(file) }
            catch { NSApp.presentError(error) }
        }
    }

    @MainActor
    static func openInPreview(_ url: URL, activates: Bool = true) async throws -> NSRunningApplication {
        let workspace = NSWorkspace.shared
        guard let preview = workspace.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
            throw PreviewUnavailable()
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        if !activates { configuration.addsToRecentItems = false }
        return try await workspace.open([url], withApplicationAt: preview, configuration: configuration)
    }

    private struct PreviewUnavailable: LocalizedError {
        var errorDescription: String? { String(localized: "Preview is unavailable.") }
    }
}
