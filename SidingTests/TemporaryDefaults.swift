import Foundation

/// テストごとの UserDefaults。suite 名を一時ディレクトリの絶対パスにして、~/Library/Preferences に plist を残さない。
/// (~/Library/Preferences に作ると、removePersistentDomain のあとも cfprefsd が空の plist を書き戻す)
/// suite 名にパスを渡せることは UserDefaults のドキュメントにない (`man defaults` にはある) ので、アプリのコードでは使わない
nonisolated func temporaryDefaults() -> UserDefaults {
    UserDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: "SidingTests-\(UUID().uuidString)").path)!
}
