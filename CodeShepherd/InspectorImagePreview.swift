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

    @State private var thumbnail: CGImage?
    @State private var loading = true
    @State private var openError: String?

    var body: some View {
        let url = Self.fileURL(path, directory: directory)
        VStack(alignment: .leading, spacing: 8) {
            if let thumbnail, let url {
                Button {
                    openError = nil
                    Task {
                        do { try await openDocument(url) }
                        catch { openError = error.localizedDescription }
                    }
                } label: {
                    let aspect = CGFloat(thumbnail.width) / CGFloat(thumbnail.height)
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: inline ? min(640, 240 * aspect) : .infinity,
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
                if showsCaption || (!loading && thumbnail == nil) {
                    Text(verbatim: caption ?? path).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
            let load = Task.detached(priority: .utility) { Self.loadThumbnail(url) }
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

    nonisolated private static func loadThumbnail(_ url: URL) -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    @MainActor
    static func openLocalImageLink(_ url: URL) -> Bool {
        guard url.scheme == nil || url.isFileURL,
              url.host?.isEmpty != false,
              url.path.hasPrefix("/"),
              UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return false }
        let file = URL(fileURLWithPath: url.path, isDirectory: false)
        Task {
            do { _ = try await openInPreview(file) }
            catch { NSApp.presentError(error) }
        }
        return true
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
