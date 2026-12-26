import { File, FileDiff, type FileContents, type SelectedLineRange } from '@pierre/diffs';
import { getOrCreateWorkerPoolSingleton } from '@pierre/diffs/worker';
import HighlightWorker from '@pierre/diffs/worker/worker.js?worker&inline';
import { buildAnnotations, toFileAnnotations, type Annotation } from './annotations';
import { renderFindings } from './findings';
import { contextMenuRange, toSide } from './lineRange';
import { inPageTargetIDs } from './links';
import type { FilePayload, FindingPayload, LineRef, OutgoingMessage, ViewOptions } from './protocol';
import { isSameFileContent } from './rerender';
import { renderOutdatedThreads, renderThreads, type ThreadHandlers } from './threads';
import './style.css';

declare global {
  interface Window {
    siding: {
      showOverview(html: string): void;
      showFile(file: FilePayload, options: ViewOptions, findings: FindingPayload[], reveal: LineRef | null): void;
      setOptions(options: ViewOptions): void;
      setFindings(findings: FindingPayload[]): void;
      revealLine(ref: LineRef): void;
      scrollToTop(): void;
    };
    webkit?: { messageHandlers?: { siding?: { postMessage(message: unknown): void } } };
  }
}

function post(message: OutgoingMessage) {
  window.webkit?.messageHandlers?.siding?.postMessage(message);
}

// 大きいファイルでもメインスレッドを止めないよう、シンタックスハイライトはワーカーで行う
const workerManager = getOrCreateWorkerPoolSingleton({
  poolOptions: { workerFactory: () => new HighlightWorker() },
  highlighterOptions: { theme: 'monokai' },
});

const root = document.getElementById('root')!;
/** 変更のあるファイルは差分 (FileDiff)、変更のないファイルは 1 つのファイル (File) で描く */
type Viewer = FileDiff<Annotation, unknown> | File<Annotation, unknown>;
let current: { instance: Viewer; file: FilePayload; container: HTMLElement } | null = null;
/** 行番号をドラッグして選んだ範囲 (右クリックで Claude に範囲ごと伝える) */
let selectedLines: SelectedLineRange | null = null;
/** 描画を待っている、スクロールして強調する行 */
let pendingReveal: { ref: LineRef; expanded: boolean } | null = null;
/** 描き直しのあとに戻すスクロール位置 */
let pendingScroll: { y: number; timer: number } | null = null;

/**
 * 同じファイルを描き直す。rerender() は差分を作り直すので、その間にページの高さが縮んでスクロールが先頭に戻ってしまう。
 * 描き直しの間は高さを保ち、描き終わったら (onPostRender で) スクロール位置を戻す
 */
function rerenderKeepingScroll() {
  if (!current) return;
  const { instance, container } = current;
  if (pendingScroll) clearTimeout(pendingScroll.timer);
  container.style.minHeight = `${container.offsetHeight}px`;
  // onPostRender が呼ばれなかったときのために、しばらくしたら高さの固定を外す
  pendingScroll = { y: window.scrollY, timer: window.setTimeout(restoreScroll, 1000) };
  instance.rerender();
}

function restoreScroll() {
  if (!pendingScroll || !current) return;
  clearTimeout(pendingScroll.timer);
  window.scrollTo(0, pendingScroll.y);
  current.container.style.minHeight = '';
  pendingScroll = null;
}

function clear() {
  current?.instance.cleanUp();
  current = null;
  selectedLines = null;
  pendingReveal = null;
  if (pendingScroll) clearTimeout(pendingScroll.timer);
  pendingScroll = null;
  root.replaceChildren();
  window.scrollTo(0, 0);
}

const threadHandlers: ThreadHandlers = {
  setResolved: (threadId, resolved) => post({ type: 'setThreadResolved', threadId, resolved }),
  reply: (threadId) => post({ type: 'replyToThread', threadId }),
  editComment: (commentId) => post({ type: 'editComment', commentId }),
  deleteComment: (commentId) => post({ type: 'deleteComment', commentId }),
};

// octicons (@primer/octicons) の copy-16 と check-16
const copyIcon =
  '<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M0 6.75C0 5.784.784 5 1.75 5h1.5a.75.75 0 0 1 0 1.5h-1.5a.25.25 0 0 0-.25.25v7.5c0 .138.112.25.25.25h7.5a.25.25 0 0 0 .25-.25v-1.5a.75.75 0 0 1 1.5 0v1.5A1.75 1.75 0 0 1 9.25 16h-7.5A1.75 1.75 0 0 1 0 14.25Z"/><path d="M5 1.75C5 .784 5.784 0 6.75 0h7.5C15.216 0 16 .784 16 1.75v7.5A1.75 1.75 0 0 1 14.25 11h-7.5A1.75 1.75 0 0 1 5 9.25Zm1.75-.25a.25.25 0 0 0-.25.25v7.5c0 .138.112.25.25.25h7.5a.25.25 0 0 0 .25-.25v-7.5a.25.25 0 0 0-.25-.25Z"/></svg>';
const checkIcon =
  '<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M13.78 4.22a.75.75 0 0 1 0 1.06l-7.25 7.25a.75.75 0 0 1-1.06 0L2.22 9.28a.751.751 0 0 1 .018-1.042.751.751 0 0 1 1.042-.018L6 10.94l6.72-6.72a.75.75 0 0 1 1.06 0Z"/></svg>';

/** ファイル名の右のコピーボタン。GitHub と同じく、押したらしばらくチェックマークにする */
function renderCopyPathButton(path: string): HTMLButtonElement {
  const button = document.createElement('button');
  button.className = 'copy-path';
  button.title = 'パスをコピー';
  button.setAttribute('aria-label', 'パスをコピー');
  button.innerHTML = copyIcon;
  let timer: number | undefined;
  button.addEventListener('click', (event) => {
    event.stopPropagation();
    post({ type: 'copyPath', path });
    button.innerHTML = checkIcon;
    button.classList.add('copied');
    clearTimeout(timer);
    timer = window.setTimeout(() => {
      button.innerHTML = copyIcon;
      button.classList.remove('copied');
    }, 1500);
  });
  return button;
}

function renderAnnotationContent({ kind, threads, findings }: Annotation): HTMLElement {
  const container = document.createElement('div');
  if (findings.length > 0) {
    container.appendChild(
      renderFindings(
        findings,
        (id) => post({ type: 'findingClicked', id }),
        (id, action) => post({ type: 'findingAction', id, action }),
      ),
    );
  }
  if (threads.length > 0) {
    container.appendChild(kind === 'file' ? renderOutdatedThreads(threads, threadHandlers) : renderThreads(threads, threadHandlers));
  }
  return container;
}

/** 表示している差分の中から、その side と行番号の行 (コードの部分) を探す */
function findLineElement(container: HTMLElement, ref: LineRef): HTMLElement | null {
  // @pierre/diffs は shadow DOM の中に描く。split では左右の列 (code[data-deletions] / code[data-additions]) に分かれ、
  // unified では 1 つの列 (code[data-unified]) で、削除行の data-line は古い行番号、それ以外は新しい行番号になる
  // (変更のない行は古い行番号を data-alt-line に持つ)。どの列も data-code を持つので、1 つのファイルの表示より先に調べる
  const shadow = [...container.children].find((element) => element.shadowRoot)?.shadowRoot;
  if (!shadow) return null;
  const line = ref.line;
  const column = shadow.querySelector(ref.side === 'LEFT' ? 'code[data-deletions]' : 'code[data-additions]');
  if (column) return column.querySelector<HTMLElement>(`[data-line="${line}"]`);
  const unified = shadow.querySelector('code[data-unified]');
  if (unified) {
    return ref.side === 'LEFT'
      ? unified.querySelector<HTMLElement>(`[data-line-type="change-deletion"][data-line="${line}"], [data-alt-line="${line}"]`)
      : unified.querySelector<HTMLElement>(`[data-line="${line}"]:not([data-line-type="change-deletion"])`);
  }
  // 1 つのファイルの表示 (File) は 1 つの列 (code[data-code]) で、左右の行番号が同じ
  return shadow.querySelector('code[data-code]')?.querySelector<HTMLElement>(`[data-line="${line}"]`) ?? null;
}

function hasRenderedLines(container: HTMLElement): boolean {
  const shadow = [...container.children].find((element) => element.shadowRoot)?.shadowRoot;
  return shadow?.querySelector('[data-line]') != null;
}

/** 待っている行が描画されていればスクロールして一瞬強調する。差分の外にたたまれていれば展開してから探す */
function tryReveal() {
  if (!pendingReveal || !current) return;
  const { instance, container } = current;
  // まだ描画されていなければ onPostRender でもう一度呼ばれる
  if (!hasRenderedLines(container)) return;
  const reveal = pendingReveal;
  const element = findLineElement(container, reveal.ref);
  if (element) {
    pendingReveal = null;
    element.scrollIntoView({ block: 'center' });
    element.animate([{ backgroundColor: 'rgba(212, 167, 44, 0.55)' }, { backgroundColor: 'rgba(212, 167, 44, 0)' }], {
      duration: 1500,
      easing: 'ease-out',
    });
    return;
  }
  if (!reveal.expanded && instance instanceof FileDiff) {
    reveal.expanded = true;
    // たたまれた範囲を展開すると描き直され、onPostRender から tryReveal がもう一度呼ばれる
    if (instance.revealLine(reveal.ref.line, reveal.ref.side === 'LEFT' ? 'deletions' : 'additions')) return;
  }
  // 差分にない行 (ファイルの外など) はあきらめる
  if (pendingReveal === reveal) pendingReveal = null;
}

function revealLine(ref: LineRef) {
  pendingReveal = { ref, expanded: false };
  tryReveal();
}

/** 表示中と同じファイルなら作り直さずにスレッドとマーカーを差し替える (スクロール位置と展開した範囲を保つ)。差し替えたら true */
function updateFileInPlace(file: FilePayload, options: ViewOptions, findings: FindingPayload[]): boolean {
  if (!current || !isSameFileContent(current.file, file)) return false;
  const { instance } = current;
  current.file = file;
  applyOptions(instance, options);
  setAnnotations(instance, file, findings);
  rerenderKeepingScroll();
  return true;
}

/** 1 つのファイルの表示には、差分の表示方法と展開の設定がない */
function applyOptions(instance: Viewer, options: ViewOptions) {
  if (!(instance instanceof FileDiff)) return;
  instance.setOptions({ ...instance.options, diffStyle: options.diffStyle, expandUnchanged: options.expandAll });
}

function setAnnotations(instance: Viewer, file: FilePayload, findings: FindingPayload[]) {
  const annotations = buildAnnotations(file, findings);
  if (instance instanceof FileDiff) instance.setLineAnnotations(annotations);
  else instance.setLineAnnotations(toFileAnnotations(annotations));
}

function renderFile(file: FilePayload, options: ViewOptions, findings: FindingPayload[]) {
  if (updateFileInPlace(file, options, findings)) return;
  clear();
  const container = document.createElement('div');
  container.className = 'file';
  root.appendChild(container);

  const oldFile: FileContents | null =
    file.baseContent == null ? null : { name: file.previousPath ?? file.path, contents: file.baseContent };
  const newFile: FileContents | null = file.headContent == null ? null : { name: file.path, contents: file.headContent };
  if (!oldFile && !newFile) {
    container.textContent = '内容がありません';
    return;
  }

  const renderAnnotation = ({ metadata }: { metadata?: Annotation }) => (metadata ? renderAnnotationContent(metadata) : undefined);
  const common = {
    stickyHeader: true,
    enableLineSelection: true,
    // 右クリックした行を getHoveredLine() で知るため、ポインタの行を追う
    lineHoverHighlight: 'number' as const,
    onLineSelected(range: SelectedLineRange | null) {
      selectedLines = range;
    },
    renderHeaderFilenameSuffix: () => renderCopyPathButton(file.path),
    onPostRender(_node: HTMLElement, _instance: unknown, phase: string) {
      if (phase === 'unmount') return;
      restoreScroll();
      tryReveal();
    },
  };
  const annotations = buildAnnotations(file, findings);
  if (file.isUnchanged && newFile) {
    const instance = new File<Annotation, unknown>(
      {
        ...common,
        renderAnnotation,
        onLineClick(props) {
          post({ type: 'lineClicked', path: file.path, side: 'RIGHT', line: props.lineNumber });
        },
      },
      workerManager,
    );
    // onPostRender が render の中で呼ばれても current を参照できるよう、先に入れておく
    current = { instance, file, container };
    instance.render({ file: newFile, containerWrapper: container, lineAnnotations: toFileAnnotations(annotations) });
    return;
  }
  const instance = new FileDiff<Annotation, unknown>(
    {
      ...common,
      diffStyle: options.diffStyle,
      expandUnchanged: options.expandAll,
      hunkSeparators: 'line-info',
      renderAnnotation,
      onLineClick(props) {
        post({
          type: 'lineClicked',
          path: file.path,
          side: props.annotationSide === 'deletions' ? 'LEFT' : 'RIGHT',
          line: props.lineNumber,
        });
      },
    },
    workerManager,
  );
  // onPostRender が render の中で呼ばれても current を参照できるよう、先に入れておく
  current = { instance, file, container };
  instance.render({
    oldFile,
    newFile,
    containerWrapper: container,
    lineAnnotations: annotations,
  } as Parameters<typeof instance.render>[0]);
}

window.siding = {
  showOverview(html) {
    clear();
    const container = document.createElement('article');
    container.className = 'overview markdown';
    // Swift の OverviewHTML がエスケープ済み / GitHub がサニタイズ済みの HTML を組み立てて渡す
    container.innerHTML = html;
    root.appendChild(container);
  },
  showFile(file, options, findings, reveal) {
    renderFile(file, options, findings);
    if (reveal) revealLine(reveal);
  },
  setOptions(options) {
    if (!current) return;
    applyOptions(current.instance, options);
    current.instance.rerender();
  },
  setFindings(findings) {
    if (!current) return;
    setAnnotations(current.instance, current.file, findings);
    rerenderKeepingScroll();
  },
  revealLine(ref) {
    revealLine(ref);
  },
  scrollToTop() {
    pendingReveal = null;
    if (pendingScroll) pendingScroll.y = 0;
    window.scrollTo(0, 0);
  },
};

// ページ内リンク (脚注など) はその場でスクロールし、それ以外は WebView の中では開かず、Swift 側で既定のブラウザに開かせる
document.addEventListener('click', (event) => {
  const anchor = (event.target as Element | null)?.closest('a');
  if (!anchor || !anchor.href) return;
  event.preventDefault();
  const ids = inPageTargetIDs(anchor.getAttribute('href'));
  if (ids) {
    ids
      .map((id) => document.getElementById(id))
      .find((element) => element)
      ?.scrollIntoView();
    return;
  }
  post({ type: 'openURL', url: anchor.href });
});

function hoveredLine(instance: Viewer): { side: 'LEFT' | 'RIGHT'; line: number } | null {
  if (instance instanceof FileDiff) {
    const hovered = instance.getHoveredLine();
    return hovered ? { side: toSide(hovered.side), line: hovered.lineNumber } : null;
  }
  // 1 つのファイルの表示 (File) は左右の行番号が同じなので、変更後の行として扱う
  const hovered = instance.getHoveredLine();
  return hovered ? { side: 'RIGHT', line: hovered.lineNumber } : null;
}

// 行の右クリックは Swift 側でメニューを出す (Claude に送る・コピー)。文字を選んでいるときは WebKit のメニュー (コピーなど) のまま
document.addEventListener('contextmenu', (event) => {
  if (!current || !window.getSelection()?.isCollapsed) return;
  const clicked = hoveredLine(current.instance);
  if (!clicked) return;
  event.preventDefault();
  post({ type: 'lineContextMenu', path: current.file.path, ...contextMenuRange(clicked, selectedLines) });
});

window.addEventListener('error', (event) => post({ type: 'error', message: String(event.message) }));
window.addEventListener('unhandledrejection', (event) => post({ type: 'error', message: String(event.reason) }));

post({ type: 'ready' });
