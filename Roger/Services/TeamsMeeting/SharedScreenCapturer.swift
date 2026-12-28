import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// Takes an image of the shared part of a Teams window. Needs the Screen
/// Recording permission and never asks for it by itself.
actor SharedScreenCapturer {
    enum Failure: Error {
        case windowNotFound
        case areaOutside
        case notEncoded
    }

    private var window: SCWindow?

    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    func image(of area: TeamsReading.SharedArea, pid: pid_t) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: try await window(at: area.windowFrame, pid: pid))
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            window = nil
            throw error
        }
        // A window filter always gives the whole window, so cut here.
        guard let crop = Self.crop(area.frame, of: area.windowFrame, imageSize: CGSize(width: image.width, height: image.height)),
              let cut = image.cropping(to: crop)
        else { throw Failure.areaOutside }
        return cut
    }

    private func window(at frame: CGRect, pid: pid_t) async throws -> SCWindow {
        if let window, Self.distance(window.frame, frame) < 4 { return window }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let own = content.windows.filter { $0.owningApplication?.processID == pid }
        guard let nearest = own.min(by: { Self.distance($0.frame, frame) < Self.distance($1.frame, frame) }),
              Self.distance(nearest.frame, frame) < 40
        else {
            window = nil
            throw Failure.windowNotFound
        }
        window = nearest
        return nearest
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    /// The area in pixels of the window image, both with the origin at the top left.
    static func crop(_ area: CGRect, of window: CGRect, imageSize: CGSize) -> CGRect? {
        guard window.width > 0, window.height > 0 else { return nil }
        let x = imageSize.width / window.width
        let y = imageSize.height / window.height
        let rect = CGRect(x: (area.minX - window.minX) * x, y: (area.minY - window.minY) * y, width: area.width * x, height: area.height * y)
            .integral
            .intersection(CGRect(origin: .zero, size: imageSize))
        return rect.isNull || rect.width < 2 || rect.height < 2 ? nil : rect
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw Failure.notEncoded }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.notEncoded }
        return data as Data
    }
}
