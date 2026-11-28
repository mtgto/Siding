import type { DiffLineAnnotation } from '@pierre/diffs';
import type { FilePayload, FindingPayload, ThreadPayload } from './protocol.ts';

/** 注釈の metadata。1 行に複数のスレッドや指摘が付くことがあるので、同じ side と行のものを 1 つにまとめる */
export type Annotation =
  | { kind: 'line'; threads: ThreadPayload[]; findings: FindingPayload[] }
  | { kind: 'outdated'; threads: ThreadPayload[] };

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
  // 範囲の指摘も line (最後の行) に付ける。GitHub のコメントと同じ位置になる
  for (const finding of findings) entry(finding.side, finding.line).findings.push(finding);

  const annotations: DiffLineAnnotation<Annotation>[] = [...grouped.values()].map(({ side, line, threads, findings }) => ({
    side: side === 'LEFT' ? 'deletions' : 'additions',
    lineNumber: line,
    metadata: { kind: 'line', threads, findings },
  }));
  if (file.outdatedThreads.length > 0) {
    // lineNumber: 0 はファイル先頭への注釈になる。削除されたファイルでは additions 側の注釈は描かれないので deletions 側に付ける
    annotations.unshift({
      side: file.headContent == null ? 'deletions' : 'additions',
      lineNumber: 0,
      metadata: { kind: 'outdated', threads: file.outdatedThreads },
    });
  }
  return annotations;
}
