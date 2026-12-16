// dev.html で描く見本。アプリで確かめにくい組み合わせ (変更のないファイル、古いスレッド、左右の指摘など) を並べる
import type { FilePayload, FindingPayload, LineRef, ThreadPayload } from './protocol.ts';

export interface Fixture {
  name: string;
  file: FilePayload;
  findings: FindingPayload[];
  reveal: LineRef | null;
}

const lines = (count: number, edit: (line: number) => string | null = () => null) =>
  Array.from({ length: count }, (_, index) => edit(index + 1) ?? `const value${index + 1} = ${index + 1};`).join('\n') + '\n';

const base = lines(60);
const head = lines(60, (line) => (line === 10 ? 'const value10 = 100; // changed' : line === 45 ? 'const value45 = compute();' : null));

function thread(id: string, side: 'LEFT' | 'RIGHT', line: number | null, overrides: Partial<ThreadPayload> = {}): ThreadPayload {
  return {
    id,
    side,
    line,
    isResolved: false,
    isOutdated: line == null,
    canResolve: true,
    hasReplyDraft: false,
    comments: [
      {
        id: `${id}-c1`,
        author: 'octocat',
        bodyHTML: `<p>スレッド ${id} のコメント</p>`,
        createdAt: '2026-12-01T00:00:00Z',
        isPending: false,
        canEdit: false,
        canDelete: false,
        url: 'https://github.com',
      },
    ],
    ...overrides,
  };
}

function finding(id: string, side: 'LEFT' | 'RIGHT', line: number | null, overrides: Partial<FindingPayload> = {}): FindingPayload {
  return {
    id,
    severity: 'must',
    title: `指摘 ${id}`,
    side,
    line,
    startLine: null,
    body: `指摘 ${id} の本文 (${line == null ? 'ファイル全体' : `${side} ${line} 行目`})`,
    suggestion: null,
    verified: null,
    fixProgress: 'none',
    isStale: false,
    canAskClaude: true,
    ...overrides,
  };
}

function file(overrides: Partial<FilePayload>): FilePayload {
  return {
    path: 'src/example.ts',
    previousPath: null,
    baseContent: base,
    headContent: head,
    isUnchanged: false,
    threads: [],
    outdatedThreads: [],
    ...overrides,
  };
}

export const fixtures: Fixture[] = [
  {
    name: '変更のあるファイル (スレッドと左右の指摘)',
    file: file({ threads: [thread('t1', 'RIGHT', 10)] }),
    findings: [finding('f1', 'RIGHT', 45), finding('f2', 'LEFT', 10, { severity: 'ask' })],
    reveal: null,
  },
  {
    name: '変更のあるファイル (差分の外の行へ移動)',
    file: file({}),
    findings: [finding('f1', 'RIGHT', 30)],
    reveal: { side: 'RIGHT', line: 30 },
  },
  {
    name: '変更のあるファイル (ファイル全体への指摘と古いスレッド)',
    file: file({ outdatedThreads: [thread('o1', 'RIGHT', null)] }),
    findings: [finding('f1', 'RIGHT', null), finding('f2', 'LEFT', null, { severity: 'ask' }), finding('f3', 'RIGHT', 10)],
    reveal: null,
  },
  {
    name: '追加したファイル',
    file: file({ baseContent: null }),
    findings: [finding('f1', 'RIGHT', 5), finding('f2', 'RIGHT', null)],
    reveal: null,
  },
  {
    name: '削除したファイル (ファイル全体への指摘と古いスレッド)',
    file: file({ headContent: null, outdatedThreads: [thread('o1', 'RIGHT', null)] }),
    findings: [finding('f1', 'RIGHT', null)],
    reveal: null,
  },
  {
    name: '差分にないファイル (左右の指摘と古いスレッド、40 行目へ移動)',
    file: file({
      path: 'src/untouched.ts',
      baseContent: base,
      headContent: base,
      isUnchanged: true,
      outdatedThreads: [thread('o1', 'RIGHT', null)],
    }),
    findings: [finding('f1', 'RIGHT', 40), finding('f2', 'LEFT', 40, { severity: 'nits' }), finding('f3', 'RIGHT', 3)],
    reveal: { side: 'RIGHT', line: 40 },
  },
  {
    name: '名前を変えただけのファイル',
    file: file({ path: 'src/renamed.ts', previousPath: 'src/original.ts', baseContent: base, headContent: base, isUnchanged: true }),
    findings: [finding('f1', 'RIGHT', 12), finding('f2', 'RIGHT', null)],
    reveal: null,
  },
];
