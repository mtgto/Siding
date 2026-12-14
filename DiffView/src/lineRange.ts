import type { SelectedLineRange } from '@pierre/diffs';

export type Side = 'LEFT' | 'RIGHT';

export interface LineRange {
  side: Side;
  start: number;
  end: number;
}

export function toSide(side: 'deletions' | 'additions' | undefined): Side {
  return side === 'deletions' ? 'LEFT' : 'RIGHT';
}

/**
 * 右クリックした行から、Claude に伝える範囲を決める。
 * 行番号をドラッグして選んだ範囲の中なら範囲全体、外 (または左右をまたぐ選択) ならその行だけ
 */
export function contextMenuRange(clicked: { side: Side; line: number }, selection: SelectedLineRange | null): LineRange {
  if (selection) {
    const side = toSide(selection.side);
    const endSide = selection.endSide == null ? side : toSide(selection.endSide);
    const start = Math.min(selection.start, selection.end);
    const end = Math.max(selection.start, selection.end);
    if (side === endSide && side === clicked.side && start <= clicked.line && clicked.line <= end) {
      return { side, start, end };
    }
  }
  return { side: clicked.side, start: clicked.line, end: clicked.line };
}
