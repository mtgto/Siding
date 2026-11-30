import AppKit
import SnapshotTesting
import SwiftUI
import Testing

// 参照画像は開発に使う Mac で記録してコミットし、その Mac でだけ比べる (CI はフォントの描画などが違うので比べない)。
// 撮り直すときは SNAPSHOT_TESTING_RECORD=failed (xcodebuild なら TEST_RUNNER_SNAPSHOT_TESTING_RECORD=failed) で実行する

/// スナップショットテストを動かすか。CI では TEST_RUNNER_SIDING_SKIP_SNAPSHOT_TESTS=1 を付けて飛ばす
nonisolated let snapshotTestsEnabled = ProcessInfo.processInfo.environment["SIDING_SKIP_SNAPSHOT_TESTS"] == nil

/// 参照画像を置くディレクトリ (`<リポジトリ>/Snapshots`)。
/// SidingTests の下に置くと、フォルダごと同期しているテストターゲットのリソースにコピーされるため外に置く
private let snapshotRoot = URL(filePath: #filePath)
    .deletingLastPathComponent()  // SidingTests/Snapshots
    .deletingLastPathComponent()  // SidingTests
    .deletingLastPathComponent()  // リポジトリ
    .appending(path: "Snapshots")

/// スナップショットの 1 pt あたりのピクセル数。外部ディスプレイの有無などで寸法・レイアウトが変わらないように固定する
private let snapshotScale: CGFloat = 1

/// backingScaleFactor を固定したウィンドウ。
/// NSHostingView はウィンドウの backingScaleFactor を `\.displayScale` として SwiftUI に渡し、レイアウトの丸めもそれに従うので、
/// 描画先のビットマップだけでなくウィンドウの scale も固定する
private final class FixedScaleWindow: NSWindow {
    override var backingScaleFactor: CGFloat { snapshotScale }
}

/// SwiftUI のビューを `size` のウィンドウに載せて撮り、記録済みの画像と比べる。
/// ウィンドウに載せるのは、List の行がウィンドウに入るまでレイアウト・描画されないため
@MainActor
func assertViewSnapshot(
    of view: some View,
    size: CGSize,
    appearance: NSAppearance.Name = .aqua,
    named name: String? = nil,
    fileID: StaticString = #fileID,
    file filePath: StaticString = #filePath,
    testName: String = #function,
    line: UInt = #line,
    column: UInt = #column
) {
    // \.colorScheme だけ変えると AppKit 側の色 (List の背景など) がマシンの設定のまま残るので、アプリごと切り替える
    let previousAppearance = NSApp.appearance
    NSApp.appearance = NSAppearance(named: appearance)
    defer { NSApp.appearance = previousAppearance }

    let window = FixedScaleWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    let hostingView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    window.contentView = hostingView
    window.layoutIfNeeded()
    hostingView.layoutSubtreeIfNeeded()

    // `<snapshotRoot>/<テストのファイル名>/<テスト名>.<連番>.png`
    let directory = snapshotRoot
        .appending(path: URL(filePath: "\(filePath)").deletingPathExtension().lastPathComponent)
    let failure = withExtendedLifetime(window) {
        verifySnapshot(
            of: hostingView as NSView, as: .fixedScaleImage, named: name, snapshotDirectory: directory.path,
            fileID: fileID, file: filePath, testName: testName, line: line, column: column)
    }
    if let failure {
        Issue.record(
            Comment(rawValue: failure),
            sourceLocation: SourceLocation(
                fileID: "\(fileID)", filePath: "\(filePath)", line: Int(line), column: Int(column)))
    }
}

extension Snapshotting where Value == NSView, Format == NSImage {
    /// `snapshotScale` 倍のビットマップに描く。
    /// 標準の `.image` はビットマップの scale を画面から決めるので、Retina の Mac と CI で寸法が変わる
    static var fixedScaleImage: Snapshotting {
        var diffing = Diffing<NSImage>.image
        // 標準の書き出しは cgImage(forProposedRect:) を通すので、Retina の Mac では 1x の画像が 2x で保存される。描いたビットマップをそのまま書く
        diffing.toData = { image in
            guard let rep = image.representations.first as? NSBitmapImageRep,
                  let data = rep.representation(using: .png, properties: [:])
            else { preconditionFailure("スナップショットのビットマップを PNG にできません") }
            return data
        }
        return Snapshotting<NSImage, NSImage>(pathExtension: "png", diffing: diffing).pullback { view in
            MainActor.assumeIsolated { render(view) }
        }
    }
}

@MainActor
private func render(_ view: NSView) -> NSImage {
    let pixelsWide = Int((view.bounds.width * snapshotScale).rounded())
    let pixelsHigh = Int((view.bounds.height * snapshotScale).rounded())
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else { preconditionFailure("\(pixelsWide)x\(pixelsHigh) のビットマップを作れません") }
    rep.size = CGSize(width: CGFloat(pixelsWide) / snapshotScale, height: CGFloat(pixelsHigh) / snapshotScale)
    view.cacheDisplay(in: view.bounds, to: rep)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
}
