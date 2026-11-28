// Swift (Siding/Models/DiffPayload.swift) とやりとりするデータの型。形を変えるときは両方を揃えること

export interface CommentPayload {
  author: string | null;
  bodyHTML: string;
  createdAt: string;
  isPending: boolean;
  url: string;
}

export interface ThreadPayload {
  id: string;
  side: 'LEFT' | 'RIGHT';
  line: number | null;
  isResolved: boolean;
  isOutdated: boolean;
  comments: CommentPayload[];
}

export interface FilePayload {
  path: string;
  previousPath: string | null;
  baseContent: string | null;
  headContent: string | null;
  threads: ThreadPayload[];
  outdatedThreads: ThreadPayload[];
}

/** 差分の行に付ける指摘 (行のある指摘だけ) */
export interface FindingPayload {
  id: string;
  severity: 'must' | 'ask' | 'nits';
  title: string;
  side: 'LEFT' | 'RIGHT';
  /** 範囲の指摘では最後の行 */
  line: number;
  startLine: number | null;
}

export interface LineRef {
  side: 'LEFT' | 'RIGHT';
  line: number;
}

export interface ViewOptions {
  diffStyle: 'unified' | 'split';
  /** 差分外の行もすべて展開して、ファイル全体を表示する */
  expandAll: boolean;
}

export type OutgoingMessage =
  | { type: 'ready' }
  | { type: 'lineClicked'; path: string; side: 'LEFT' | 'RIGHT'; line: number }
  | { type: 'findingClicked'; id: string }
  | { type: 'openURL'; url: string }
  | { type: 'error'; message: string };
