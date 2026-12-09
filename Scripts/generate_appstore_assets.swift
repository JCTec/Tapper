#!/usr/bin/env swift
//
// Renders Tapper's branded App Store screenshots, Instagram posts, and README
// artwork.
//
//     swift Scripts/generate_appstore_assets.swift
//
// or, more usually, via the lane that captures fresh screenshots first:
//
//     bundle exec fastlane screenshots
//
// Captions, palettes, and device targets all come from Marketing/copy.json.
// Run it from the repository root, or set TAPPER_PROJECT_ROOT.
//
// Every target renders on its own. A target whose captures are missing is
// skipped, the others are still written, and the run exits 1 at the end with
// a warning per missing size.
//
// Environment overrides:
//   TAPPER_PROJECT_ROOT   repository root (default: current directory)
//   SCREENSHOT_INPUT_DIR  where raw captures live (default: search order below)
//   APPSTORE_OUTPUT_DIR   App Store asset output (default: AppStoreAssets)
//   DOCS_ASSET_DIR        README artwork output (default: docs/assets)
//   INSTAGRAM_OUTPUT_DIR  Instagram post output (default: the `instagram.directory`
//                         in Marketing/copy.json)

import AppKit
import Foundation

// Line-buffer stdout so progress lines and stderr warnings interleave in the
// order they happen, including when fastlane captures the output.
setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Paths

let environment = ProcessInfo.processInfo.environment

let projectRoot = URL(
    fileURLWithPath: environment["TAPPER_PROJECT_ROOT"] ?? FileManager.default.currentDirectoryPath,
    isDirectory: true
)

func resolvedDirectory(_ override: String?, default defaultPath: String) -> URL {
    if let override, !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    return projectRoot.appendingPathComponent(defaultPath, isDirectory: true)
}

let outputRoot = resolvedDirectory(environment["APPSTORE_OUTPUT_DIR"], default: "AppStoreAssets")
let docsAssetRoot = resolvedDirectory(environment["DOCS_ASSET_DIR"], default: "docs/assets")
let copyFile = projectRoot.appendingPathComponent("Marketing/copy.json")
let legacyCaptureRoot = projectRoot.appendingPathComponent("AppStoreSimulatorCaptures", isDirectory: true)
let fastlaneCaptureRoot = projectRoot.appendingPathComponent("fastlane/screenshots/en-US", isDirectory: true)

// MARK: - Configuration model

struct MarketingCopy: Decodable {
    struct Gradient: Decodable {
        let top: [CGFloat]
        let bottom: [CGFloat]
    }

    struct App: Decodable {
        let name: String
        let tagline: String
        let heroMeta: String
        let heroGradient: Gradient
        let heroTitleColor: [CGFloat]
        let heroSubtitleColor: [CGFloat]
        let heroMetaColor: [CGFloat]
    }

    struct Screenshot: Decodable {
        let id: String
        let showcaseFilename: String
        let title: String
        let subtitle: String
        let gradient: Gradient
        let titleColor: [CGFloat]
        let subtitleColor: [CGFloat]

        /// Raw captures keep their `id` as the filename.
        var plainFilename: String { "\(id).png" }
    }

    struct Target: Decodable {
        let id: String
        let displayName: String
        let width: CGFloat
        let height: CGFloat
        /// File-name prefix of the raw capture: `<captureName>-<screenshot id>.png`.
        /// For simulator captures it is the simulator name; by-hand captures
        /// (such as "iPhone Duo inner") use any name that is not a simulator.
        let captureName: String
        /// Why App Store Connect needs this size. Printed when the size is
        /// missing and written into the generated README.
        let requirement: String
        let plainDirectory: String?
        let showcaseDirectory: String
        /// Corner radius of the framed screen, as a fraction of its width.
        let frameCorner: CGFloat
        let limit: Int?
        /// The target whose captures feed the README hero and feature strip.
        let readmeArtwork: Bool?

        var size: NSSize { NSSize(width: width, height: height) }
        var acceptedDimensions: String { "\(Int(width))x\(Int(height))" }
        var captureFilenamePattern: String { "\(captureName)-<id>.png" }

        func captureFilename(for screenshot: Screenshot) -> String {
            "\(captureName)-\(screenshot.id).png"
        }
    }

    struct Instagram: Decodable {
        let directory: String
        let width: CGFloat
        let height: CGFloat
        /// The target whose captures are reused; its `frameCorner` rounds the screen.
        let sourceTarget: String
        /// Screenshot ids, in posting order. Each reuses that screenshot's
        /// title, palette, and `showcaseFilename`.
        let screenshots: [String]

        var size: NSSize { NSSize(width: width, height: height) }
    }

    let app: App
    let screenshots: [Screenshot]
    let instagram: Instagram
    let targets: [Target]
}

struct GenerationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func color(_ components: [CGFloat]) throws -> NSColor {
    guard components.count == 3 || components.count == 4 else {
        throw GenerationError(message: "Colors must have 3 or 4 components, got \(components.count).")
    }
    return NSColor(
        calibratedRed: components[0] / 255,
        green: components[1] / 255,
        blue: components[2] / 255,
        alpha: components.count == 4 ? components[3] : 1
    )
}

func gradient(_ value: MarketingCopy.Gradient) throws -> NSGradient? {
    NSGradient(starting: try color(value.top), ending: try color(value.bottom))
}

func message(_ error: Error) -> String {
    (error as? GenerationError)?.message ?? error.localizedDescription
}

func warn(_ text: String) {
    FileHandle.standardError.write(Data("warning: \(text)\n".utf8))
}

/// Reports the problem and stops, rather than letting Swift dump a stack trace.
func fail(_ error: Error) -> Never {
    FileHandle.standardError.write(Data("error: \(message(error))\n".utf8))
    exit(1)
}

func loadCopy() -> MarketingCopy {
    do {
        guard FileManager.default.fileExists(atPath: copyFile.path) else {
            throw GenerationError(message: "Missing marketing copy at \(copyFile.path). Run from the repository root or set TAPPER_PROJECT_ROOT.")
        }
        return try JSONDecoder().decode(MarketingCopy.self, from: try Data(contentsOf: copyFile))
    } catch {
        fail(error)
    }
}

let copy = loadCopy()

// MARK: - Source resolution

/// Directories searched for raw captures, in order: `$SCREENSHOT_INPUT_DIR`,
/// fastlane's snapshot output, then the committed captures. Every directory
/// uses the same `<captureName>-<id>.png` naming.
var captureDirectories: [URL] {
    var directories: [URL] = []
    if let override = environment["SCREENSHOT_INPUT_DIR"], !override.isEmpty {
        directories.append(URL(fileURLWithPath: override, isDirectory: true))
    }
    directories.append(fastlaneCaptureRoot)
    directories.append(legacyCaptureRoot)
    return directories
}

struct ResolvedCapture {
    let item: MarketingCopy.Screenshot
    let url: URL
    let image: NSImage
}

/// Finds and loads every capture a target needs before anything is drawn, so a
/// missing file never leaves a half-finished output folder behind.
func resolveCaptures(for target: MarketingCopy.Target, items: [MarketingCopy.Screenshot]) throws -> [ResolvedCapture] {
    let directories = captureDirectories
    var resolved: [ResolvedCapture] = []
    var missing: [String] = []

    for item in items {
        let filename = target.captureFilename(for: item)
        let candidates = directories.map { $0.appendingPathComponent(filename) }
        guard let match = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            missing.append(item.id)
            continue
        }
        resolved.append(ResolvedCapture(item: item, url: match, image: try loadImage(match)))
    }

    guard missing.isEmpty else {
        let searched = directories.map { "    - \($0.path)" }.joined(separator: "\n")
        throw GenerationError(message: """
            No capture for \(missing.joined(separator: ", ")).
              Looked for "\(target.captureFilenamePattern)" in:
            \(searched)
            """)
    }
    return resolved
}

/// Pixel size of a capture, read from its bitmap rather than its point size.
func pixelSize(of image: NSImage) -> NSSize {
    guard let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
        return image.size
    }
    return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
}

// MARK: - Drawing primitives

func removeAndCreateDirectory(_ url: URL) throws {
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

func loadImage(_ url: URL) throws -> NSImage {
    guard let image = NSImage(contentsOf: url) else {
        throw GenerationError(message: "Could not load \(url.path)")
    }
    return image
}

func aspectFillRect(source: NSSize, target: NSSize) -> NSRect {
    let scale = max(target.width / source.width, target.height / source.height)
    let width = source.width * scale
    let height = source.height * scale
    return NSRect(
        x: (target.width - width) / 2,
        y: (target.height - height) / 2,
        width: width,
        height: height
    )
}

func rectFromTop(canvas: NSSize, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
    NSRect(x: x, y: canvas.height - y - height, width: width, height: height)
}

func drawText(
    _ text: String,
    canvas: NSSize,
    topY: CGFloat,
    width: CGFloat,
    font: NSFont,
    color: NSColor,
    lineHeight: CGFloat,
    alignment: NSTextAlignment = .center
) -> CGFloat {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineSpacing = 0
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight

    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph
    ]

    let attributed = NSAttributedString(string: text, attributes: attributes)
    let measured = ceil(attributed.boundingRect(
        with: NSSize(width: width, height: 10_000),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
    ).height)
    // Draw into a slightly taller rect so descenders are never clipped, but
    // report the measured height so the caller can stack the next element.
    let height = max(lineHeight * 2, measured + 20)
    let rect = rectFromTop(
        canvas: canvas,
        x: alignment == .left ? 0 : (canvas.width - width) / 2,
        y: topY,
        width: width,
        height: height
    )
    attributed.draw(in: rect)
    return measured
}

func renderBitmap(size: NSSize, _ draw: () -> Void) throws -> NSBitmapImageRep {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width),
        pixelsHigh: Int(size.height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw GenerationError(message: "Could not create a \(Int(size.width))x\(Int(size.height)) bitmap context")
    }

    bitmap.size = size
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw GenerationError(message: "Could not create graphics context")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()

    return bitmap
}

/// Saves without an alpha channel: App Store Connect rejects screenshots with
/// transparency. Check with `sips -g hasAlpha <file>`, which should print `no`.
func savePNG(_ bitmap: NSBitmapImageRep, to url: URL) throws {
    guard let cgImage = bitmap.cgImage,
          let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil,
              width: cgImage.width,
              height: cgImage.height,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: sRGB,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          ) else {
        throw GenerationError(message: "Could not flatten \(url.lastPathComponent)")
    }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))

    guard let flat = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:]) else {
        throw GenerationError(message: "Could not encode \(url.lastPathComponent)")
    }
    try png.write(to: url)
}

func image(from bitmap: NSBitmapImageRep) -> NSImage {
    let image = NSImage(size: NSSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
    image.addRepresentation(bitmap)
    return image
}

/// Writes a width-constrained copy, so the README pulls a few hundred KB
/// instead of the multi-megabyte upload assets.
func saveScaledCopy(of bitmap: NSBitmapImageRep, width: CGFloat, to url: URL) throws {
    let source = image(from: bitmap)
    let height = (width * CGFloat(bitmap.pixelsHigh) / CGFloat(bitmap.pixelsWide)).rounded()
    let size = NSSize(width: width, height: height)

    let scaled = try renderBitmap(size: size) {
        source.draw(
            in: NSRect(origin: .zero, size: size),
            from: NSRect(origin: .zero, size: source.size),
            operation: .copy,
            fraction: 1
        )
    }
    try savePNG(scaled, to: url)
}

/// The screenshot inset used by every showcase render: rounded rect, drop
/// shadow, hairline highlight.
func drawInsetScreenshot(_ source: NSImage, in rect: NSRect, cornerRadius: CGFloat, shadowBlur: CGFloat, shadowOffset: CGFloat, shadowAlpha: CGFloat = 0.34, strokeWidth: CGFloat) {
    let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(shadowAlpha)
    shadow.shadowBlurRadius = shadowBlur
    shadow.shadowOffset = NSSize(width: 0, height: -shadowOffset)
    shadow.set()
    NSColor.black.withAlphaComponent(0.16).setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    source.draw(
        in: rect,
        from: NSRect(origin: .zero, size: source.size),
        operation: .sourceOver,
        fraction: 1
    )
    NSGraphicsContext.restoreGraphicsState()

    NSColor.white.withAlphaComponent(0.18).setStroke()
    path.lineWidth = strokeWidth
    path.stroke()
}

// MARK: - App Store renders

func renderPlain(source: NSImage, target: MarketingCopy.Target, to url: URL) throws {
    let output = try renderBitmap(size: target.size) {
        NSColor.black.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: target.size)).fill()
        source.draw(
            in: aspectFillRect(source: source.size, target: target.size),
            from: NSRect(origin: .zero, size: source.size),
            operation: .sourceOver,
            fraction: 1
        )
    }
    try savePNG(output, to: url)
}

/// One layout for every canvas shape. Geometry was designed on the 1320-wide
/// iPhone canvas; text scales with the canvas width, capped so wide canvases
/// (iPad, Duo inner) do not get oversized captions. The frame is as wide as the
/// iPhone design allows and narrower on short canvases (iPad, Duo outer) so it
/// always fits below the captions.
struct Layout {
    let canvas: NSSize

    var scale: CGFloat { min(canvas.width / 1320, 1.45) }
    func s(_ value: CGFloat) -> CGFloat { value * scale }

    var top: CGFloat { canvas.height * 0.052 }
    var bottomMargin: CGFloat { canvas.height * 0.045 }
    var titleWidth: CGFloat { canvas.width * 0.85 }
    var subtitleWidth: CGFloat { canvas.width * 0.80 }

    func frame(below captionBottom: CGFloat, aspect: CGFloat) -> NSRect {
        let available = canvas.height - captionBottom - bottomMargin
        let width = min(canvas.width * 0.717, available * aspect)
        return rectFromTop(
            canvas: canvas,
            x: (canvas.width - width) / 2,
            y: captionBottom,
            width: width,
            height: width / aspect
        )
    }
}

@discardableResult
func renderShowcase(
    source: NSImage,
    item: MarketingCopy.Screenshot,
    target: MarketingCopy.Target,
    to url: URL
) throws -> NSBitmapImageRep {
    let canvas = target.size
    let layout = Layout(canvas: canvas)
    let titleColor = try color(item.titleColor)
    let subtitleColor = try color(item.subtitleColor)
    let background = try gradient(item.gradient)
    let aspect = source.size.width / source.size.height

    let output = try renderBitmap(size: canvas) {
        background?.draw(in: NSRect(origin: .zero, size: canvas), angle: -90)

        // Each element starts below the measured height of the one above, so a
        // title that wraps pushes everything down instead of overlapping.
        let titleHeight = drawText(
            item.title,
            canvas: canvas,
            topY: layout.top,
            width: layout.titleWidth,
            font: NSFont.systemFont(ofSize: layout.s(92), weight: .black),
            color: titleColor,
            lineHeight: layout.s(106)
        )
        let subtitleTop = layout.top + titleHeight + layout.s(28)
        let subtitleHeight = drawText(
            item.subtitle,
            canvas: canvas,
            topY: subtitleTop,
            width: layout.subtitleWidth,
            font: NSFont.systemFont(ofSize: layout.s(44), weight: .semibold),
            color: subtitleColor,
            lineHeight: layout.s(56)
        )

        let rect = layout.frame(below: subtitleTop + subtitleHeight + layout.s(80), aspect: aspect)
        drawInsetScreenshot(
            source,
            in: rect,
            cornerRadius: rect.width * target.frameCorner,
            shadowBlur: layout.s(54),
            shadowOffset: layout.s(22),
            shadowAlpha: 0.34,
            strokeWidth: layout.s(3)
        )
    }

    try savePNG(output, to: url)
    return output
}

// MARK: - Instagram posts

/// A simpler cousin of the showcase: one large title, no subtitle, and a big
/// screen that runs off the bottom edge so the canvas reads as a banner.
/// Geometry is designed on the 1080-wide 4:5 canvas and scales with its width.
func renderInstagramPost(
    source: NSImage,
    item: MarketingCopy.Screenshot,
    frameCorner: CGFloat,
    canvas: NSSize,
    to url: URL
) throws {
    let scale = canvas.width / 1080
    func s(_ value: CGFloat) -> CGFloat { value * scale }
    let titleColor = try color(item.titleColor)
    let background = try gradient(item.gradient)
    let aspect = source.size.width / source.size.height

    let output = try renderBitmap(size: canvas) {
        background?.draw(in: NSRect(origin: .zero, size: canvas), angle: -90)

        let titleTop = s(88)
        let titleHeight = drawText(
            item.title,
            canvas: canvas,
            topY: titleTop,
            width: canvas.width * 0.86,
            font: NSFont.systemFont(ofSize: s(88), weight: .black),
            color: titleColor,
            lineHeight: s(100)
        )

        // Full-height frame, deliberately taller than what is left of the
        // canvas: the bottom is cut off by the canvas edge.
        let width = canvas.width * 0.64
        let rect = rectFromTop(
            canvas: canvas,
            x: (canvas.width - width) / 2,
            y: titleTop + titleHeight + s(60),
            width: width,
            height: width / aspect
        )
        drawInsetScreenshot(
            source,
            in: rect,
            cornerRadius: width * frameCorner,
            shadowBlur: s(48),
            shadowOffset: s(18),
            shadowAlpha: 0.30,
            strokeWidth: s(3)
        )
    }
    try savePNG(output, to: url)
}

func renderInstagram(from rendered: RenderedTarget, sourceTarget: MarketingCopy.Target, to directory: URL) throws {
    let config = copy.instagram
    var posts: [(ResolvedCapture, MarketingCopy.Screenshot)] = []
    for id in config.screenshots {
        guard let capture = rendered.captures.first(where: { $0.item.id == id }) else {
            throw GenerationError(message: "Instagram screenshot \"\(id)\" is not among the \(sourceTarget.id) captures; check `instagram.screenshots` in Marketing/copy.json.")
        }
        posts.append((capture, capture.item))
    }

    try removeAndCreateDirectory(directory)
    for (capture, item) in posts {
        try renderInstagramPost(
            source: capture.image,
            item: item,
            frameCorner: sourceTarget.frameCorner,
            canvas: config.size,
            to: directory.appendingPathComponent(item.showcaseFilename)
        )
    }

    let size = "\(Int(config.width))x\(Int(config.height))"
    let files = posts.map { "- `\($0.1.showcaseFilename)` — \($0.1.title)" }.joined(separator: "\n")
    let readme = """
    # Tapper Instagram Posts

    Generated from the \(sourceTarget.displayName) captures on \(Date.now.formatted(.iso8601.year().month().day())).

    **This directory is generated — do not edit it by hand.** Every run replaces
    its entire contents. Titles, palettes, and the post list live in the
    `instagram` section of `Marketing/copy.json`.

    \(posts.count) feed posts at `\(size)` (4:5 portrait), in posting order:

    \(files)

    Re-render with `bundle exec fastlane marketing`.

    """
    try readme.write(to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    print("Generated \(posts.count) Instagram post(s) at \(size) in \(directory.path)")
}

// MARK: - README artwork

func renderHero(sources: [NSImage], to url: URL) throws {
    let canvas = NSSize(width: 2400, height: 1000)
    let background = try gradient(copy.app.heroGradient)
    let titleColor = try color(copy.app.heroTitleColor)
    let subtitleColor = try color(copy.app.heroSubtitleColor)
    let metaColor = try color(copy.app.heroMetaColor)
    let iconURL = projectRoot.appendingPathComponent("Tapper/Assets.xcassets/AppIcon.appiconset/appstore.png")
    let icon = FileManager.default.fileExists(atPath: iconURL.path) ? try loadImage(iconURL) : nil

    let output = try renderBitmap(size: canvas) {
        background?.draw(in: NSRect(origin: .zero, size: canvas), angle: -90)

        let leftMargin: CGFloat = 150

        if let icon {
            let iconRect = rectFromTop(canvas: canvas, x: leftMargin, y: 250, width: 190, height: 190)
            let iconPath = NSBezierPath(roundedRect: iconRect, xRadius: 42, yRadius: 42)
            NSGraphicsContext.saveGraphicsState()
            iconPath.addClip()
            icon.draw(
                in: iconRect,
                from: NSRect(origin: .zero, size: icon.size),
                operation: .sourceOver,
                fraction: 1
            )
            NSGraphicsContext.restoreGraphicsState()
        }

        let textRect = rectFromTop(canvas: canvas, x: leftMargin, y: 480, width: 1100, height: 190)
        NSAttributedString(
            string: copy.app.name,
            attributes: [
                .font: NSFont.systemFont(ofSize: 150, weight: .black),
                .foregroundColor: titleColor
            ]
        ).draw(in: textRect)

        let taglineRect = rectFromTop(canvas: canvas, x: leftMargin, y: 660, width: 1000, height: 170)
        let taglineParagraph = NSMutableParagraphStyle()
        taglineParagraph.lineSpacing = 8
        NSAttributedString(
            string: copy.app.tagline,
            attributes: [
                .font: NSFont.systemFont(ofSize: 54, weight: .medium),
                .foregroundColor: subtitleColor,
                .paragraphStyle: taglineParagraph
            ]
        ).draw(in: taglineRect)

        let metaRect = rectFromTop(canvas: canvas, x: leftMargin, y: 775, width: 1050, height: 60)
        NSAttributedString(
            string: copy.app.heroMeta,
            attributes: [
                .font: NSFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: metaColor
            ]
        ).draw(in: metaRect)

        // Screenshots stepped across the right-hand side.
        let phoneWidth: CGFloat = 340
        let spacing: CGFloat = 375
        let startX: CGFloat = 1290
        for (index, source) in sources.prefix(3).enumerated() {
            let height = phoneWidth * source.size.height / source.size.width
            let stagger = CGFloat(index) * 34
            let rect = rectFromTop(
                canvas: canvas,
                x: startX + CGFloat(index) * spacing,
                y: 116 + stagger,
                width: phoneWidth,
                height: height
            )
            drawInsetScreenshot(
                source,
                in: rect,
                cornerRadius: 30,
                shadowBlur: 34,
                shadowOffset: 14,
                strokeWidth: 2
            )
        }
    }

    try savePNG(output, to: url)
}

func copyAppIcon(to directory: URL, filename: String, width: CGFloat?) throws {
    let source = projectRoot.appendingPathComponent("Tapper/Assets.xcassets/AppIcon.appiconset/appstore.png")
    guard FileManager.default.fileExists(atPath: source.path) else {
        throw GenerationError(message: "Missing app icon at \(source.path)")
    }

    let destination = directory.appendingPathComponent(filename)

    // Re-encoded rather than copied, even at full size, so the alpha channel
    // the asset catalog's PNG carries is dropped.
    let icon = try loadImage(source)
    let side = width ?? pixelSize(of: icon).width
    let size = NSSize(width: side, height: side)
    let scaled = try renderBitmap(size: size) {
        icon.draw(
            in: NSRect(origin: .zero, size: size),
            from: NSRect(origin: .zero, size: icon.size),
            operation: .copy,
            fraction: 1
        )
    }
    try savePNG(scaled, to: destination)
}

// MARK: - Generated inventory

struct TargetResult {
    let target: MarketingCopy.Target
    /// Why the target was not rendered; nil when it was.
    let problem: String?
    let imageCount: Int
    /// Directories its captures came from, relative to the project root.
    let sourceDirectories: [String]
}

func relativePath(_ url: URL) -> String {
    let root = projectRoot.standardizedFileURL.path + "/"
    let path = url.standardizedFileURL.path
    return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
}

func writeReadme(results: [TargetResult]) throws {
    let date = Date.now.formatted(.iso8601.year().month().day())

    var sources: [String] = []
    for directory in results.flatMap(\.sourceDirectories) where !sources.contains(directory) {
        sources.append(directory)
    }
    let sourceDescription = sources.isEmpty
        ? "no captures"
        : "captures in " + sources.map { "`\($0)`" }.joined(separator: " and ")

    var rows: [String] = []
    for result in results {
        let target = result.target
        let status = result.problem == nil ? "rendered (\(result.imageCount))" : "**missing**"
        let folders = [target.plainDirectory, target.showcaseDirectory].compactMap { $0 }
        for folder in folders {
            let kind = folder == target.plainDirectory ? "bare" : "captioned"
            rows.append("| `\(folder)/` | \(target.displayName), \(kind) | `\(target.acceptedDimensions)` | \(status) | \(target.requirement) |")
        }
    }

    let readme = """
    # Tapper App Store Assets

    Generated from \(sourceDescription) on \(date).

    **This directory is generated — do not edit it by hand.** Every run replaces
    its entire contents. Captions, palettes, and sizes live in `Marketing/copy.json`.

    ## Contents

    | Folder | Size | Pixels | Status | Requirement |
    | --- | --- | --- | --- | --- |
    \(rows.joined(separator: "\n"))

    `AppIcon-1024.png` is copied from the app icon asset catalog. Every image is
    saved without an alpha channel, which App Store Connect requires.

    ## Refreshing

    ```sh
    bundle exec fastlane screenshots   # capture on every device, then render
    bundle exec fastlane marketing     # re-render from existing captures
    ```

    The iPhone Duo inner display cannot be captured automatically; see
    `docs/SCREENSHOTS.md`.

    """
    try readme.write(to: outputRoot.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
}

// MARK: - Main

struct RenderedTarget {
    let captures: [ResolvedCapture]
    let showcases: [NSBitmapImageRep]
}

func render(target: MarketingCopy.Target) throws -> RenderedTarget {
    let items = target.limit.map { Array(copy.screenshots.prefix($0)) } ?? copy.screenshots
    let captures = try resolveCaptures(for: target, items: items)

    for capture in captures where pixelSize(of: capture.image) != target.size {
        let actual = pixelSize(of: capture.image)
        warn("\(capture.url.lastPathComponent) is \(Int(actual.width))x\(Int(actual.height)), not \(target.acceptedDimensions); the plain render will be cropped.")
    }

    let showcaseDirectory = outputRoot.appendingPathComponent(target.showcaseDirectory, isDirectory: true)
    try removeAndCreateDirectory(showcaseDirectory)

    var plainDirectory: URL?
    if let plain = target.plainDirectory {
        let directory = outputRoot.appendingPathComponent(plain, isDirectory: true)
        try removeAndCreateDirectory(directory)
        plainDirectory = directory
    }

    var showcases: [NSBitmapImageRep] = []
    for capture in captures {
        if let plainDirectory {
            try renderPlain(
                source: capture.image,
                target: target,
                to: plainDirectory.appendingPathComponent(capture.item.plainFilename)
            )
        }
        showcases.append(try renderShowcase(
            source: capture.image,
            item: capture.item,
            target: target,
            to: showcaseDirectory.appendingPathComponent(capture.item.showcaseFilename)
        ))
    }
    return RenderedTarget(captures: captures, showcases: showcases)
}

/// Mirrors fresh captures into `AppStoreSimulatorCaptures/` as
/// `<captureName>-<id>.png`, so `fastlane marketing` can re-render every size
/// offline from committed files.
func mirrorToCommittedCaptures(_ captures: [ResolvedCapture], target: MarketingCopy.Target) throws {
    let committedPath = legacyCaptureRoot.standardizedFileURL.path
    try FileManager.default.createDirectory(at: legacyCaptureRoot, withIntermediateDirectories: true)

    for capture in captures where capture.url.deletingLastPathComponent().standardizedFileURL.path != committedPath {
        let mirrored = legacyCaptureRoot.appendingPathComponent(target.captureFilename(for: capture.item))
        if FileManager.default.fileExists(atPath: mirrored.path) {
            try FileManager.default.removeItem(at: mirrored)
        }
        try FileManager.default.copyItem(at: capture.url, to: mirrored)
    }
}

func renderReadmeArtwork(_ rendered: RenderedTarget) throws {
    try removeAndCreateDirectory(docsAssetRoot)
    try renderHero(sources: rendered.captures.map(\.image), to: docsAssetRoot.appendingPathComponent("hero.png"))
    try copyAppIcon(to: docsAssetRoot, filename: "app-icon.png", width: 256)
    for (index, showcase) in rendered.showcases.enumerated() {
        let filename = String(format: "feature-%02d.png", index + 1)
        try saveScaledCopy(of: showcase, width: 620, to: docsAssetRoot.appendingPathComponent(filename))
    }
    print("Generated README artwork in \(docsAssetRoot.path)")
}

func generate() throws {
    guard copy.targets.contains(where: { $0.readmeArtwork == true }) else {
        throw GenerationError(message: "No target in Marketing/copy.json sets `readmeArtwork`, so there is no source for the README artwork.")
    }
    guard copy.targets.contains(where: { $0.id == copy.instagram.sourceTarget }) else {
        throw GenerationError(message: "`instagram.sourceTarget` \"\(copy.instagram.sourceTarget)\" is not a target id in Marketing/copy.json.")
    }

    try removeAndCreateDirectory(outputRoot)

    var results: [TargetResult] = []
    var readmeSource: RenderedTarget?
    var instagramSource: RenderedTarget?

    for target in copy.targets {
        do {
            let rendered = try render(target: target)
            try mirrorToCommittedCaptures(rendered.captures, target: target)
            if target.readmeArtwork == true {
                readmeSource = rendered
            }
            if target.id == copy.instagram.sourceTarget {
                instagramSource = rendered
            }

            var sources: [String] = []
            for capture in rendered.captures {
                let directory = relativePath(capture.url.deletingLastPathComponent())
                if !sources.contains(directory) { sources.append(directory) }
            }
            results.append(TargetResult(target: target, problem: nil, imageCount: rendered.captures.count, sourceDirectories: sources))
            print("Rendered \(rendered.captures.count) screenshot(s) for \(target.displayName) at \(target.acceptedDimensions)")
        } catch {
            results.append(TargetResult(target: target, problem: message(error), imageCount: 0, sourceDirectories: []))
            print("Skipped \(target.displayName) at \(target.acceptedDimensions): captures missing")
        }
    }

    try copyAppIcon(to: outputRoot, filename: "AppIcon-1024.png", width: nil)
    try writeReadme(results: results)
    print("Generated App Store assets in \(outputRoot.path)")

    // Left untouched when its source size is missing, rather than wiped.
    if let readmeSource {
        try renderReadmeArtwork(readmeSource)
    } else {
        warn("README artwork in \(docsAssetRoot.path) was not regenerated because its source size is missing.")
    }

    let instagramRoot = resolvedDirectory(environment["INSTAGRAM_OUTPUT_DIR"], default: copy.instagram.directory)
    if let instagramSource, let target = copy.targets.first(where: { $0.id == copy.instagram.sourceTarget }) {
        try renderInstagram(from: instagramSource, sourceTarget: target, to: instagramRoot)
    } else {
        warn("Instagram posts in \(instagramRoot.path) were not regenerated because their source size \"\(copy.instagram.sourceTarget)\" is missing.")
    }

    let missing = results.filter { $0.problem != nil }
    guard missing.isEmpty else {
        for result in missing {
            let target = result.target
            warn("""
                \(target.displayName) (\(target.acceptedDimensions)) was not rendered.
                  \(target.requirement)
                  \(result.problem ?? "")
                """)
        }
        throw GenerationError(message: "\(missing.count) of \(results.count) App Store sizes are missing; see the warnings above.")
    }
}

do {
    try generate()
} catch {
    fail(error)
}
