import assert from 'node:assert/strict';
import { test } from 'node:test';
import { buildAnnotations } from './annotations.ts';
import type { FilePayload, ThreadPayload } from './protocol.ts';

function thread(id: string, side: 'LEFT' | 'RIGHT', line: number | null): ThreadPayload {
  return { id, side, line, isResolved: false, isOutdated: line == null, comments: [] };
}

function file(overrides: Partial<FilePayload>): FilePayload {
  return { path: 'a.rb', previousPath: null, baseContent: 'old', headContent: 'new', threads: [], outdatedThreads: [], ...overrides };
}

test('groups threads on the same side and line into one annotation', () => {
  const annotations = buildAnnotations(file({ threads: [thread('t1', 'RIGHT', 3), thread('t2', 'RIGHT', 3), thread('t3', 'LEFT', 3)] }));
  assert.equal(annotations.length, 2);
  assert.deepEqual(annotations.map((a) => [a.side, a.lineNumber]), [['additions', 3], ['deletions', 3]]);
  assert.deepEqual(annotations[0].metadata?.threads.map((t) => t.id), ['t1', 't2']);
});

test('puts outdated threads at the top of the file on the additions side', () => {
  const annotations = buildAnnotations(file({ outdatedThreads: [thread('o', 'RIGHT', null)] }));
  assert.deepEqual([annotations[0].side, annotations[0].lineNumber, annotations[0].metadata?.kind], ['additions', 0, 'outdated']);
});

test('puts outdated threads of a deleted file on the deletions side so that they are shown', () => {
  // @pierre/diffs は削除されたファイルでは additions 側のファイル先頭の注釈を描かない
  const annotations = buildAnnotations(file({ headContent: null, outdatedThreads: [thread('o', 'RIGHT', null)] }));
  assert.deepEqual([annotations[0].side, annotations[0].lineNumber], ['deletions', 0]);
});
