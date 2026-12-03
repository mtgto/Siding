#!/bin/bash
# Siding/Models・Services・Stores が本物の保存先 (UserDefaults.standard、Keychain、Application Support と、
# それらを束ねた LiveStorage) を参照していないかを調べる。テストはこれらの層を直接動かすので、保存先は引数で受け取る
set -euo pipefail

cd "$(dirname "$0")/.."

# git grep -E は macOS では \b を単語境界として扱わないので、境界は文字クラスで書く
pattern='\.standard([^[:alnum:]_]|$)|UserDefaults\(\)|KeychainStore|applicationSupportDirectory|LiveStorage|= \.shared([^[:alnum:]_]|$)'

status=0
git grep --untracked -nE "$pattern" -- Siding/Models Siding/Services Siding/Stores ':!Siding/Services/KeychainStore.swift' || status=$?
if [ "$status" -eq 0 ]; then
    echo "本物の保存先にはアプリ層 (Siding/SidingApp.swift、Siding/Views、Siding/LiveStorage.swift) からだけ触れます。上の箇所は引数で受け取り、既定値も付けないでください" >&2
    exit 1
fi
# 1 は見つからなかったとき。それ以外は git grep 自体の失敗
[ "$status" -eq 1 ] || exit "$status"
