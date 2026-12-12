import Foundation

/// レビューの観点 (設定の「レビュー」で書く)。Claude のシステムプロンプトに入れる。
/// Issue の有無や PR の種類での使い分けは、この文章で Claude に指示する
nonisolated enum ReviewInstructions {
    /// UserDefaults のキー。値がなければ `defaultText` を使う
    static let key = "ReviewInstructions"

    static let defaultText = """
        - コードは my-review スキルの観点で見る
        - PR 本文の説明が差分と合っているか確かめる (本文にあるのに差分にない変更、差分にあるのに本文にない変更、事実と違う説明)
        - PR 本文に動作確認の内容が書かれていて、変更に見合っているか確かめる。書かれていなければ、それ自体を問題として扱う。lint の修正や依存の更新のように CI が通れば十分な PR は、CI の結果 (`gh pr checks`) で足りるとしてよい。確認していないと書かれていることは、確認しなくてよいかを見る
        - PR が Issue に紐付いていれば (`gh pr view --json closingIssuesReferences`、本文の Issue へのリンク)、Issue を `gh` で読み、書かれた要件・仕様を満たしているか確かめる。1 つの Issue を複数の PR で進めることがあるので、この PR では扱わないと本文に書かれた要件は指摘しない。Issue がなければ飛ばす
        """
}
