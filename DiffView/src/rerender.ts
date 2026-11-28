import type { FilePayload } from './protocol.ts';

/**
 * 表示中のファイルと同じ内容 (パスと変更前後の中身が同じ) か。
 * 同じなら作り直さずにスレッドとマーカーだけ差し替えて、スクロール位置と展開した範囲を保つ
 * (pending review に積んだ・外したあとの描き直しで、先頭に戻らないように)
 */
export function isSameFileContent(shown: FilePayload, next: FilePayload): boolean {
  return (
    shown.path === next.path &&
    shown.previousPath === next.previousPath &&
    shown.baseContent === next.baseContent &&
    shown.headContent === next.headContent
  );
}
