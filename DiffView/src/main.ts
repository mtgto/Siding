import { FileDiff, type FileContents } from '@pierre/diffs';
import { getOrCreateWorkerPoolSingleton } from '@pierre/diffs/worker';
import HighlightWorker from '@pierre/diffs/worker/worker.js?worker&inline';
import { buildAnnotations, type Annotation } from './annotations';
import { renderFindings } from './findings';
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
  highlighterOptions: {},
});

const root = document.getElementById('root')!;
let current: { instance: FileDiff<Annotation, unknown>; file: FilePayload; container: HTMLElement } | null = null;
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

function renderLineAnnotation(threads: Annotation['threads'], findings: FindingPayload[]): HTMLElement {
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
  if (threads.length > 0) container.appendChild(renderThreads(threads, threadHandlers));
  return container;
}

/** 表示している差分の中から、その side と行番号の行 (コードの部分) を探す */
function findLineElement(container: HTMLElement, ref: LineRef): HTMLElement | null {
  // @pierre/diffs は shadow DOM の中に描く。split では左右の列 (code[data-deletions] / code[data-additions]) に分かれ、
  // unified では 1 つの列 (code[data-unified]) で、削除行の data-line は古い行番号、それ以外は新しい行番号になる
  // (変更のない行は古い行番号を data-alt-line に持つ)
  const shadow = [...container.children].find((element) => element.shadowRoot)?.shadowRoot;
  if (!shadow) return null;
  const line = ref.line;
  const column = shadow.querySelector(ref.side === 'LEFT' ? 'code[data-deletions]' : 'code[data-additions]');
  if (column) return column.querySelector<HTMLElement>(`[data-line="${line}"]`);
  const unified = shadow.querySelector('code[data-unified]');
  if (!unified) return null;
  return ref.side === 'LEFT'
    ? unified.querySelector<HTMLElement>(`[data-line-type="change-deletion"][data-line="${line}"], [data-alt-line="${line}"]`)
    : unified.querySelector<HTMLElement>(`[data-line="${line}"]:not([data-line-type="change-deletion"])`);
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
  if (!reveal.expanded) {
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
  instance.setOptions({ ...instance.options, diffStyle: options.diffStyle, expandUnchanged: options.expandAll });
  instance.setLineAnnotations(buildAnnotations(file, findings));
  rerenderKeepingScroll();
  return true;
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

  const instance = new FileDiff<Annotation, unknown>(
    {
      diffStyle: options.diffStyle,
      expandUnchanged: options.expandAll,
      themeType: 'system',
      hunkSeparators: 'line-info',
      renderAnnotation(annotation) {
        const metadata = annotation.metadata;
        if (!metadata) return undefined;
        return metadata.kind === 'outdated'
          ? renderOutdatedThreads(metadata.threads, threadHandlers)
          : renderLineAnnotation(metadata.threads, metadata.findings);
      },
      onPostRender(_node, _instance, phase) {
        if (phase === 'unmount') return;
        restoreScroll();
        tryReveal();
      },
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
    lineAnnotations: buildAnnotations(file, findings),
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
    current.instance.setOptions({ ...current.instance.options, diffStyle: options.diffStyle, expandUnchanged: options.expandAll });
    current.instance.rerender();
  },
  setFindings(findings) {
    if (!current) return;
    current.instance.setLineAnnotations(buildAnnotations(current.file, findings));
    rerenderKeepingScroll();
  },
  revealLine(ref) {
    revealLine(ref);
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

window.addEventListener('error', (event) => post({ type: 'error', message: String(event.message) }));
window.addEventListener('unhandledrejection', (event) => post({ type: 'error', message: String(event.reason) }));

post({ type: 'ready' });
