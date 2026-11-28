import type { ThreadPayload } from './protocol';

function formatDate(iso: string): string {
  const date = new Date(iso);
  return Number.isNaN(date.getTime()) ? iso : date.toLocaleString('ja-JP');
}

function renderThread(thread: ThreadPayload): HTMLElement {
  // 解決済みのスレッドはたたんでおく
  const details = document.createElement('details');
  details.className = 'thread';
  details.open = !thread.isResolved;
  if (thread.isResolved) details.classList.add('resolved');

  const summary = document.createElement('summary');
  const first = thread.comments[0];
  const labels = [thread.isResolved ? '解決済み' : null, thread.isOutdated ? 'outdated' : null].filter(Boolean);
  summary.textContent = `${first?.author ?? '(不明)'} ほか ${thread.comments.length} 件${labels.length ? ` (${labels.join(', ')})` : ''}`;
  details.appendChild(summary);

  for (const comment of thread.comments) {
    const item = document.createElement('div');
    item.className = 'comment';
    const header = document.createElement('div');
    header.className = 'comment-header';
    const author = document.createElement('strong');
    author.textContent = comment.author ?? '(不明)';
    const link = document.createElement('a');
    link.href = comment.url;
    link.textContent = formatDate(comment.createdAt);
    header.append(author, ' ', link);
    if (comment.isPending) {
      const badge = document.createElement('span');
      badge.className = 'badge pending';
      badge.textContent = '未送信';
      header.append(' ', badge);
    }
    const body = document.createElement('div');
    body.className = 'comment-body markdown';
    // GitHub がサニタイズ済みの HTML (bodyHTML) なのでそのまま入れる
    body.innerHTML = comment.bodyHTML;
    item.append(header, body);
    details.appendChild(item);
  }
  return details;
}

/** 1 行に付くスレッド (複数可) の注釈 */
export function renderThreads(threads: ThreadPayload[]): HTMLElement {
  const container = document.createElement('div');
  container.className = 'threads';
  for (const thread of threads) container.appendChild(renderThread(thread));
  return container;
}

/** 現在の行番号がない (outdated の) スレッドをファイルの先頭にまとめて出す */
export function renderOutdatedThreads(threads: ThreadPayload[]): HTMLElement {
  const details = document.createElement('details');
  details.className = 'outdated-threads';
  const summary = document.createElement('summary');
  summary.textContent = `outdated のスレッド (${threads.length})`;
  details.append(summary, renderThreads(threads));
  return details;
}
