// Swift (Siding/Models/DiffPayload.swift) とやりとりするデータの型。形を変えるときは両方を揃えること

export interface CommentPayload {
  id: string;
  author: string | null;
  bodyHTML: string;
  createdAt: string;
  isPending: boolean;
  /** 自分の未送信のコメントで、編集できる */
  canEdit: boolean;
  /** 自分の未送信の返信で、削除できる (スレッドの最初のコメントは積んだ指摘なので、指摘リストの「取り消す」で外す) */
  canDelete: boolean;
  url: string;
}

export interface ThreadPayload {
  id: string;
  side: 'LEFT' | 'RIGHT';
  line: number | null;
  isResolved: boolean;
  isOutdated: boolean;
  /** 解決済みにする・未解決に戻す・返信することができる (自分の未送信のコメントだけのスレッドはできない) */
  canResolve: boolean;
  /** Siding が送った指摘のスレッドで、Claude の返信の下書きがある */
  hasReplyDraft: boolean;
  comments: CommentPayload[];
}

export interface FilePayload {
  path: string;
  previousPath: string | null;
  baseContent: string | null;
  headContent: string | null;
  /** 変更前後が同じ (PR の差分にないファイルなど)。差分として描くと 1 行も描かれないので、1 つのファイルとして描く */
  isUnchanged: boolean;
  threads: ThreadPayload[];
  outdatedThreads: ThreadPayload[];
}

/** 修正案を試させた進み具合 (Swift の FindingList.FixProgress) */
export type FixProgress = 'none' | 'requested' | 'trying' | 'verified' | 'failed';

/** 差分に付ける未決の指摘 */
export interface FindingPayload {
  id: string;
  severity: 'must' | 'ask' | 'nits';
  title: string;
  side: 'LEFT' | 'RIGHT';
  /** 範囲の指摘では最後の行。ファイル全体への指摘は null */
  line: number | null;
  startLine: number | null;
  body: string;
  suggestion: string | null;
  /** 修正案を試した結果 (実行したコマンドと結果、試せなかった理由) */
  verified: string | null;
  fixProgress: FixProgress;
  /** 古いコミットへの指摘 (積めない。再確認を頼める) */
  isStale: boolean;
  /** Claude が起動していて、相談や修正案を頼める */
  canAskClaude: boolean;
}

/** 指摘のカードのボタン (Swift の FindingAction) */
export type FindingAction = 'queue' | 'dismiss' | 'discuss' | 'try-fix' | 'recheck';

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
  /** 行を右クリックした。選択した範囲の中なら範囲全体、外ならその行だけ (start <= end) */
  | { type: 'lineContextMenu'; path: string; side: 'LEFT' | 'RIGHT'; start: number; end: number }
  | { type: 'findingClicked'; id: string }
  | { type: 'findingAction'; id: string; action: FindingAction }
  | { type: 'setThreadResolved'; threadId: string; resolved: boolean }
  | { type: 'replyToThread'; threadId: string }
  | { type: 'editComment'; commentId: string }
  | { type: 'deleteComment'; commentId: string }
  | { type: 'openURL'; url: string }
  | { type: 'copyPath'; path: string }
  | { type: 'error'; message: string };
