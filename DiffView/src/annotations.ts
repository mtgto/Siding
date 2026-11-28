import type { DiffLineAnnotation } from '@pierre/diffs';
import type { FilePayload, ThreadPayload } from './protocol.ts';

/** 注釈の metadata。1 行に複数のスレッドが付くことがあるのでまとめる */
export type Annotation = { kind: 'threads'; threads: ThreadPayload[] } | { kind: 'outdated'; threads: ThreadPayload[] };

export function buildAnnotations(file: FilePayload): DiffLineAnnotation<Annotation>[] {
  const grouped = new Map<string, ThreadPayload[]>();
  for (const thread of file.threads) {
    if (thread.line == null) continue;
    const key = `${thread.side}:${thread.line}`;
    grouped.set(key, [...(grouped.get(key) ?? []), thread]);
  }
  const annotations: DiffLineAnnotation<Annotation>[] = [...grouped.values()].map((threads) => ({
    side: threads[0].side === 'LEFT' ? 'deletions' : 'additions',
    lineNumber: threads[0].line!,
    metadata: { kind: 'threads', threads },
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
