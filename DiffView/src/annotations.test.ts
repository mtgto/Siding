import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import { buildAnnotations, toFileAnnotations } from './annotations.ts';
import type { FilePayload, FindingPayload, ThreadPayload } from './protocol.ts';

function thread(id: string, side: 'LEFT' | 'RIGHT', line: number | null): ThreadPayload {
  return { id, side, line, isResolved: false, isOutdated: line == null, canResolve: true, hasReplyDraft: false, comments: [] };
}

function finding(id: string, side: 'LEFT' | 'RIGHT', line: number | null, startLine: number | null = null): FindingPayload {
  return {
    id,
    severity: 'must',
    title: id,
    side,
    line,
    startLine,
    body: '',
    suggestion: null,
    verified: null,
    fixProgress: 'none',
    isStale: false,
    canAskClaude: true,
  };
}

function file(overrides: Partial<FilePayload>): FilePayload {
  return {
    path: 'a.rb',
    previousPath: null,
    baseContent: 'old',
    headContent: 'new',
    isUnchanged: false,
    threads: [],
    outdatedThreads: [],
    ...overrides,
  };
}

test('groups threads on the same side and line into one annotation', () => {
  const annotations = buildAnnotations(
    file({ threads: [thread('t1', 'RIGHT', 3), thread('t2', 'RIGHT', 3), thread('t3', 'LEFT', 3)] }),
    [],
  );
  assert.equal(annotations.length, 2);
  assert.deepEqual(
    annotations.map((a) => [a.side, a.lineNumber]),
    [
      ['additions', 3],
      ['deletions', 3],
    ],
  );
  assert.deepEqual(
    annotations[0].metadata?.threads.map((t) => t.id),
    ['t1', 't2'],
  );
});

test('puts outdated threads at the top of the file on the additions side', () => {
  const annotations = buildAnnotations(file({ outdatedThreads: [thread('o', 'RIGHT', null)] }), []);
  assert.deepEqual([annotations[0].side, annotations[0].lineNumber, annotations[0].metadata?.kind], ['additions', 0, 'file']);
});

test('puts outdated threads of a deleted file on the deletions side so that they are shown', () => {
  // @pierre/diffs は削除されたファイルでは additions 側のファイル先頭の注釈を描かない
  const annotations = buildAnnotations(file({ headContent: null, outdatedThreads: [thread('o', 'RIGHT', null)] }), []);
  assert.deepEqual([annotations[0].side, annotations[0].lineNumber], ['deletions', 0]);
});

test('puts a finding on the whole file at the top of the file', () => {
  // side は行があるときだけ意味を持つ。LEFT でもファイルの先頭に出す
  const annotations = buildAnnotations(file({}), [finding('f1', 'LEFT', null), finding('f2', 'RIGHT', 1)]);
  assert.deepEqual(
    annotations.map((a) => [a.side, a.lineNumber, a.metadata.kind, a.metadata.findings.map((f) => f.id)]),
    [
      ['additions', 0, 'file', ['f1']],
      ['additions', 1, 'line', ['f2']],
    ],
  );
});

test('puts a finding on a whole deleted file on the deletions side so that it is shown', () => {
  const annotations = buildAnnotations(file({ headContent: null }), [finding('f1', 'RIGHT', null)]);
  assert.deepEqual(
    annotations.map((a) => [a.side, a.lineNumber]),
    [['deletions', 0]],
  );
});

test('shares one annotation between outdated threads and findings on the whole file', () => {
  const annotations = buildAnnotations(file({ outdatedThreads: [thread('o', 'RIGHT', null)] }), [finding('f1', 'RIGHT', null)]);
  assert.equal(annotations.length, 1);
  assert.deepEqual([annotations[0].metadata.threads.map((t) => t.id), annotations[0].metadata.findings.map((f) => f.id)], [['o'], ['f1']]);
});

test('merges a thread and a finding on the same line into one annotation', () => {
  const annotations = buildAnnotations(file({ threads: [thread('t1', 'RIGHT', 3)] }), [finding('f1', 'RIGHT', 3)]);
  assert.equal(annotations.length, 1);
  assert.deepEqual([annotations[0].side, annotations[0].lineNumber], ['additions', 3]);
  const metadata = annotations[0].metadata;
  assert.equal(metadata?.kind, 'line');
  assert.deepEqual(
    metadata?.threads.map((t) => t.id),
    ['t1'],
  );
  assert.deepEqual(metadata?.kind === 'line' ? metadata.findings.map((f) => f.id) : null, ['f1']);
});

test('puts a LEFT finding on the deletions side', () => {
  const annotations = buildAnnotations(file({}), [finding('f1', 'LEFT', 5)]);
  assert.deepEqual(
    annotations.map((a) => [a.side, a.lineNumber]),
    [['deletions', 5]],
  );
});

test('anchors a range finding at its last line', () => {
  const annotations = buildAnnotations(file({}), [finding('f1', 'RIGHT', 9, 4)]);
  assert.deepEqual(
    annotations.map((a) => [a.side, a.lineNumber]),
    [['additions', 9]],
  );
});

test('a file without changes merges both sides of a line into one annotation', () => {
  const annotations = toFileAnnotations(
    buildAnnotations(file({ threads: [thread('t', 'RIGHT', 3)], outdatedThreads: [thread('o', 'RIGHT', null)] }), [
      finding('left', 'LEFT', 3),
      finding('right', 'RIGHT', 5),
      finding('whole', 'RIGHT', null),
    ]),
  );
  assert.deepEqual(
    annotations.map(({ lineNumber, metadata }) => ({
      lineNumber,
      kind: metadata.kind,
      threads: metadata.threads.map((thread) => thread.id),
      findings: metadata.findings.map((finding) => finding.id),
    })),
    [
      { lineNumber: 0, kind: 'file', threads: ['o'], findings: ['whole'] },
      { lineNumber: 3, kind: 'line', threads: ['t'], findings: ['left'] },
      { lineNumber: 5, kind: 'line', threads: [], findings: ['right'] },
    ],
  );
});
