import AppKit
import SwiftTerm
import SwiftUI

/// SwiftTerm のターミナルでプロセスを起動して持っておく。
/// SwiftUI のビューが作り直されても (ペインを隠して出し直しても) プロセスが続くように、ビューは ClaudePane が持つこちらで保持する
final class ClaudeTerminalHost: ClaudeTerminal, LocalProcessTerminalViewDelegate {
    let view: LocalProcessTerminalView
    private weak var pane: ClaudePane?
    private var controlJMonitor: Any?

    init(launch: TerminalLaunch, pane: ClaudePane) {
        self.pane = pane
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.processDelegate = self
        // SwiftTerm は Ctrl+J を入力メソッドに渡さず LF として送る。
        // macSKK などが Ctrl+J をモード切り替えに使うので、入力メソッドにだけ渡してターミナルには送らない
        controlJMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view, view.window?.firstResponder === view,
                  event.modifierFlags.intersection([.shift, .control, .option, .command]) == .control,
                  event.charactersIgnoringModifiers == "j" else { return event }
            _ = view.inputContext?.handleEvent(event)
            return nil
        }
        view.startProcess(
            executable: launch.executable,
            args: launch.args,
            environment: launch.environment.map { "\($0.key)=\($0.value)" },
            currentDirectory: nil
        )
    }

    isolated deinit {
        if let controlJMonitor { NSEvent.removeMonitor(controlJMonitor) }
    }

    func send(_ text: String) {
        view.send(txt: text)
    }

    func focus() {
        view.window?.makeFirstResponder(view)
    }

    func terminate() {
        view.terminate()
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        pane?.processTerminated(self, exitCode: exitCode)
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        pane?.processFailedToStart(self, message: "プロセスを起動できませんでした: \(error)")
    }
}

/// ClaudeTerminalHost のターミナルを表示する
struct ClaudeTerminalView: NSViewRepresentable {
    let host: ClaudeTerminalHost

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if host.view.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            attach(to: container)
        }
    }

    private func attach(to container: NSView) {
        host.view.removeFromSuperview()
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.width, .height]
        container.addSubview(host.view)
    }
}

/// レビューウィンドウの下部のペイン。状態に応じてターミナル、準備中、チェックアウトの設定の選択、切断、エラーを出す
struct ClaudePaneView: View {
    let pane: ClaudePane

    var body: some View {
        VStack(spacing: 0) {
            if let notice = pane.notice, pane.state == .running {
                banner(Label(notice, systemImage: "exclamationmark.triangle"))
            }
            if case .exited(let code) = pane.state {
                banner(
                    HStack {
                        Label(code.map { "切断されました (終了コード \($0))" } ?? "切断されました", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if pane.sessionMayBeMissing {
                            Text("セッションが見つからなかった可能性があります")
                                .foregroundStyle(.secondary)
                            Button("新しいセッションで開始") { Task { await pane.startNewSession() } }
                                .disabled(pane.isLocked)
                        }
                        Button("再接続") { Task { await pane.reconnect() } }
                            .disabled(pane.isLocked)
                            .keyboardShortcut(.defaultAction)
                    }
                )
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch pane.state {
        case .notConfigured:
            EmptyView()
        case .preparing:
            ProgressView("worktree を準備しています…")
        case .choosingProfile(let profiles):
            CheckoutProfileChooser(profiles: profiles) { profile in
                Task { await pane.chooseProfile(profile) }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Claude を起動できませんでした", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .textSelection(.enabled)
            } actions: {
                Button("再試行") { Task { await pane.start() } }
            }
        case .running, .exited:
            // 切断後もターミナルの最後の画面は残しておく
            if let host = pane.terminal as? ClaudeTerminalHost {
                ClaudeTerminalView(host: host)
            }
        }
    }

    private func banner(_ content: some View) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
    }
}

/// 置き場所が複数あるリポジトリで、Claude をどこで起動するかを選ぶ。前回使った置き場所を既定のボタンにする
struct ClaudeLocationChooser: View {
    let locations: [WorkspaceConfig]
    let lastUsed: UUID?
    let choose: (WorkspaceConfig) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Claude を起動する置き場所を選んでください")
                .font(.headline)
            HStack {
                ForEach(locations) { location in
                    if location.id == lastUsed {
                        Button(location.name) { choose(location) }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                            .help("前回使った置き場所: \(location.location.summary)")
                    } else {
                        Button(location.name) { choose(location) }
                            .help(location.location.summary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// worktree を初めて作るときに、どのチェックアウトの設定で作るかを選ぶ。最初の設定を既定のボタンにする
struct CheckoutProfileChooser: View {
    let profiles: [WorkspaceConfig.CheckoutProfile]
    /// nil ならすべてチェックアウトする
    let choose: (WorkspaceConfig.CheckoutProfile?) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("worktree にチェックアウトするディレクトリを選んでください")
                .font(.headline)
            HStack {
                ForEach(profiles) { profile in
                    let button = Button(profile.name) { choose(profile) }
                        .help(profile.directories.joined(separator: "\n"))
                    if profile.id == profiles.first?.id {
                        button
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                    } else {
                        button
                    }
                }
                Button("すべてチェックアウト") { choose(nil) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
