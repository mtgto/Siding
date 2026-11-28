import { FileDiff, type FileContents } from '@pierre/diffs';
import { getOrCreateWorkerPoolSingleton } from '@pierre/diffs/worker';
import HighlightWorker from '@pierre/diffs/worker/worker.js?worker&inline';
import { buildAnnotations, type Annotation } from './annotations';
import type { FilePayload, OutgoingMessage, ViewOptions } from './protocol';
import { renderOutdatedThreads, renderThreads } from './threads';
import './style.css';

declare global {
  interface Window {
    siding: {
      showOverview(html: string): void;
      showFile(file: FilePayload, options: ViewOptions): void;
      setOptions(options: ViewOptions): void;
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
let current: { instance: FileDiff<Annotation, unknown>; file: FilePayload } | null = null;

function clear() {
  current?.instance.cleanUp();
  current = null;
  root.replaceChildren();
  window.scrollTo(0, 0);
}

function renderFile(file: FilePayload, options: ViewOptions) {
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
        return metadata.kind === 'outdated' ? renderOutdatedThreads(metadata.threads) : renderThreads(metadata.threads);
      },
      onLineClick(props) {
        post({ type: 'lineClicked', path: file.path, side: props.annotationSide === 'deletions' ? 'LEFT' : 'RIGHT', line: props.lineNumber });
      },
    },
    workerManager,
  );
  instance.render({
    oldFile,
    newFile,
    containerWrapper: container,
    lineAnnotations: buildAnnotations(file),
  } as Parameters<typeof instance.render>[0]);
  current = { instance, file };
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
  showFile(file, options) {
    renderFile(file, options);
  },
  setOptions(options) {
    if (!current) return;
    current.instance.setOptions({ ...current.instance.options, diffStyle: options.diffStyle, expandUnchanged: options.expandAll });
    current.instance.rerender();
  },
};

// リンクは WebView の中では開かず、Swift 側で既定のブラウザに開かせる
document.addEventListener('click', (event) => {
  const anchor = (event.target as Element | null)?.closest('a');
  if (!anchor || !anchor.href) return;
  event.preventDefault();
  post({ type: 'openURL', url: anchor.href });
});

window.addEventListener('error', (event) => post({ type: 'error', message: String(event.message) }));
window.addEventListener('unhandledrejection', (event) => post({ type: 'error', message: String(event.reason) }));

post({ type: 'ready' });
