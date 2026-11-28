import CryptoKit
import SwiftUI
import UIKit

/// Tesla's picture of the owner's car, framed like SPARC's Cybertruck art: the car fills a 3:2 frame
/// in front of a soft studio light. Each picture is downloaded once and kept on the phone.
struct CarRenderView: View {
    let urls: [URL]
    let accessibilityText: String
    let charging: Bool
    var glow = true
    @ObservedObject private var renders = CarRenders.shared

    var body: some View {
        ZStack {
            StudioLight()
            if let image = renders.image(for: urls) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .transition(.opacity)
            } else {
                Image(systemName: "car.side.fill").resizable().scaledToFit()
                    .foregroundStyle(Color(white: 0.22))
                    .padding(.horizontal, 48).padding(.vertical, 60)
            }
            if charging && glow { ChargingGlow() }
        }
        .aspectRatio(1.5, contentMode: .fit)
        .animation(.easeOut(duration: 0.35), value: renders.image(for: urls) != nil)
        .task(id: urls) { await renders.load(urls) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText + (charging ? ", charging" : ""))
        .accessibilityIdentifier("vehicle.teslaRender")
    }
}

/// The soft grey halo behind the car, as in the Cybertruck art.
private struct StudioLight: View {
    var body: some View {
        GeometryReader { proxy in
            Ellipse()
                .fill(RadialGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.06), .clear],
                                     center: .center, startRadius: 0, endRadius: proxy.size.width * 0.48))
                .frame(width: proxy.size.width * 0.96, height: proxy.size.height * 0.78)
                .position(x: proxy.size.width / 2, y: proxy.size.height * 0.5)
                .blur(radius: 18)
        }
        .accessibilityHidden(true)
    }
}

/// A green light under the car while it charges. It breathes slowly, or stays still with Reduce Motion.
private struct ChargingGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false
    var body: some View {
        GeometryReader { proxy in
            Ellipse()
                .fill(RadialGradient(colors: [SPARCTheme.spark.opacity(0.55), .clear], center: .center,
                                     startRadius: 0, endRadius: proxy.size.width * 0.4))
                .frame(width: proxy.size.width * 0.8, height: proxy.size.height * 0.16)
                .position(x: proxy.size.width / 2, y: proxy.size.height * 0.86)
                .blur(radius: 10)
                .opacity(reduceMotion ? 0.9 : (bright ? 1 : 0.5))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 4).repeatForever(autoreverses: true)) { bright = true }
        }
    }
}

/// Downloads, frames and keeps Tesla's car pictures. The first address that answers wins; the rest are
/// the same car in its usual paint or wheels, for the few combinations the service won't draw.
@MainActor
final class CarRenders: ObservableObject {
    static let shared = CarRenders()

    @Published private var images: [String: UIImage] = [:]
    private var loading: Set<String> = []
    private var failedAt: [String: Date] = [:]
    private let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CarRenders", isDirectory: true)
    }()

    func image(for urls: [URL]) -> UIImage? {
        guard let key = Self.key(urls) else { return nil }
        return images[key]
    }

    func load(_ urls: [URL]) async {
        guard let key = Self.key(urls), images[key] == nil, !loading.contains(key) else { return }
        // A picture that couldn't be fetched is tried again after ten minutes, not on every screen.
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < 600 { return }
        loading.insert(key)
        defer { loading.remove(key) }
        let file = folder.appendingPathComponent(key + ".png")
        if let image = await Task.detached(priority: .userInitiated, operation: { () -> UIImage? in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return UIImage(data: data, scale: 3)
        }).value {
            images[key] = image
            return
        }
        for url in urls {
            guard let framed = await Self.fetchFramed(url) else { continue }
            let folder = folder
            await Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? framed.data.write(to: file, options: .atomic)
            }.value
            images[key] = framed.image
            return
        }
        failedAt[key] = Date()
    }

    private static func key(_ urls: [URL]) -> String? {
        guard !urls.isEmpty else { return nil }
        // The version changes whenever the framing does, so pictures framed the old way are fetched again.
        let joined = (["frame-2"] + urls.map(\.absoluteString)).joined(separator: "|")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct Framed: @unchecked Sendable { let image: UIImage; let data: Data }

    private static func fetchFramed(_ url: URL) async -> Framed? {
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
        request.setValue("image/png", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count < 12_000_000, data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return await Task.detached(priority: .userInitiated) { frame(data) }.value
    }

    /// Cuts away the empty canvas around the car and centres it in a 3:2 frame, so every model
    /// fills the card the way the Cybertruck art does.
    nonisolated private static func frame(_ data: Data) -> Framed? {
        guard let source = UIImage(data: data)?.cgImage else { return nil }
        let width = source.width, height = source.height
        guard width > 0, height > 0, width * height <= 12_000_000 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The car is the rows and columns with several solid pixels. Tesla's pictures carry a few faint
        // specks near their edges; counting those would leave the car small in the middle of the card.
        var columns = [Int](repeating: 0, count: width), rows = [Int](repeating: 0, count: height)
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where pixels[row + x * 4 + 3] > 64 { columns[x] += 1; rows[y] += 1 }
        }
        guard let minX = columns.firstIndex(where: { $0 >= 4 }), let maxX = columns.lastIndex(where: { $0 >= 4 }),
              let minY = rows.firstIndex(where: { $0 >= 4 }), let maxY = rows.lastIndex(where: { $0 >= 4 }),
              // A picture with no car in it (or a flat background) is not shown.
              maxX > minX, maxY > minY, maxX - minX < width - 2 || maxY - minY < height - 2 else { return nil }
        let car = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        var canvasWidth = car.width / 0.94
        var canvasHeight = canvasWidth / 1.5
        if car.height > canvasHeight * 0.9 { canvasHeight = car.height / 0.9; canvasWidth = canvasHeight * 1.5 }
        let size = CGSize(width: canvasWidth.rounded(), height: canvasHeight.rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        // The whole picture is drawn, car centred, so its soft shadow stays; the specks fall outside the frame.
        let framed = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: source).draw(in: CGRect(x: size.width / 2 - car.midX, y: size.height / 2 - car.midY,
                                                     width: CGFloat(width), height: CGFloat(height)))
        }
        guard let png = framed.pngData(), let image = UIImage(data: png, scale: 3) else { return nil }
        return Framed(image: image, data: png)
    }
}
