import type { DiffLineAnnotation, LineAnnotation as FileLineAnnotation } from '@pierre/diffs';
import type { FilePayload, FindingPayload, ThreadPayload } from './protocol.ts';

/** 注釈の metadata。1 行に複数のスレッドや指摘が付くことがあるので、同じ side と行のものを 1 つにまとめる */
export type Annotation =
  | { kind: 'line'; threads: ThreadPayload[]; findings: FindingPayload[] }
  /** ファイルの先頭に出す、ファイル全体への指摘と outdated のスレッド */
  | { kind: 'file'; threads: ThreadPayload[]; findings: FindingPayload[] };

type LineAnnotation = { side: 'LEFT' | 'RIGHT'; line: number; threads: ThreadPayload[]; findings: FindingPayload[] };

export function buildAnnotations(file: FilePayload, findings: FindingPayload[]): DiffLineAnnotation<Annotation>[] {
  const grouped = new Map<string, LineAnnotation>();
  const entry = (side: 'LEFT' | 'RIGHT', line: number) => {
    const key = `${side}:${line}`;
    let value = grouped.get(key);
    if (!value) {
      value = { side, line, threads: [], findings: [] };
      grouped.set(key, value);
    }
    return value;
  };
  for (const thread of file.threads) {
    if (thread.line == null) continue;
    entry(thread.side, thread.line).threads.push(thread);
  }
  const fileFindings: FindingPayload[] = [];
  for (const finding of findings) {
    if (finding.line == null) fileFindings.push(finding);
    // 範囲の指摘も line (最後の行) に付ける。GitHub のコメントと同じ位置になる
    else entry(finding.side, finding.line).findings.push(finding);
  }

  const annotations: DiffLineAnnotation<Annotation>[] = [...grouped.values()].map(({ side, line, threads, findings }) => ({
    side: side === 'LEFT' ? 'deletions' : 'additions',
    lineNumber: line,
    metadata: { kind: 'line', threads, findings },
  }));
  if (file.outdatedThreads.length > 0 || fileFindings.length > 0) {
    // lineNumber: 0 はファイル先頭への注釈になる (1 行目に付けると、1 行目が差分の外にたたまれているときに出ない)。
    // 削除されたファイルでは additions 側の注釈は描かれないので deletions 側に付ける
    annotations.unshift({
      side: file.headContent == null ? 'deletions' : 'additions',
      lineNumber: 0,
      metadata: { kind: 'file', threads: file.outdatedThreads, findings: fileFindings },
    });
  }
  return annotations;
}

/** 変更のないファイルを 1 つのファイルとして描くときの注釈。左右の行番号が同じなので side を外し、同じ行のものをまとめる */
export function toFileAnnotations(annotations: DiffLineAnnotation<Annotation>[]): FileLineAnnotation<Annotation>[] {
  const merged = new Map<string, FileLineAnnotation<Annotation>>();
  for (const { lineNumber, metadata } of annotations) {
    const key = `${metadata.kind}:${lineNumber}`;
    const existing = merged.get(key)?.metadata;
    const next: Annotation =
      existing?.kind === 'line' && metadata.kind === 'line'
        ? { kind: 'line', threads: [...existing.threads, ...metadata.threads], findings: [...existing.findings, ...metadata.findings] }
        : metadata;
    // @pierre/diffs の注釈の型は metadata の union を分配するので、union のままの metadata は代入できない
    merged.set(key, { lineNumber, metadata: next } as FileLineAnnotation<Annotation>);
  }
  return [...merged.values()];
}
