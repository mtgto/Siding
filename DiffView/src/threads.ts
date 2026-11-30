import type { ThreadPayload } from './protocol';

function formatDate(iso: string): string {
  const date = new Date(iso);
  return Number.isNaN(date.getTime()) ? iso : date.toLocaleString('ja-JP');
}

/** スレッドへの操作 (Swift の setThreadResolved / replyToThread / editComment / deleteComment) */
export interface ThreadHandlers {
  setResolved(threadId: string, resolved: boolean): void;
  reply(threadId: string): void;
  editComment(commentId: string): void;
  deleteComment(commentId: string): void;
}

/** スレッドの下に出す返信ボタンの文言。出さないときは null */
export function replyButtonLabel(thread: ThreadPayload): string | null {
  if (!thread.canResolve) return null;
  return thread.hasReplyDraft ? '下書きで返信…' : '返信…';
}

/** スレッドの下に出す解決ボタン。押すと isResolved を反転した状態にする。出さないときは null */
export function resolveButton(thread: ThreadPayload): { label: string; resolved: boolean } | null {
  if (!thread.canResolve) return null;
  return thread.isResolved ? { label: '未解決に戻す', resolved: false } : { label: '解決済みにする', resolved: true };
}

function renderThread(thread: ThreadPayload, handlers: ThreadHandlers): HTMLElement {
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
    if (comment.canEdit) {
      // スレッドの返信・解決ボタンと同じく、本文の下に置く
      const actions = document.createElement('div');
      actions.className = 'comment-actions';
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = '編集…';
      button.addEventListener('click', (event) => {
        event.stopPropagation();
        // シートは Swift 側で開く
        handlers.editComment(comment.id);
      });
      actions.appendChild(button);
      if (comment.canDelete) {
        const remove = document.createElement('button');
        remove.type = 'button';
        remove.textContent = '削除';
        remove.addEventListener('click', (event) => {
          event.stopPropagation();
          // 消せたら Swift がスレッドを取り直して描き直すので、それまでは押せなくする
          remove.disabled = true;
          button.disabled = true;
          remove.textContent = '削除中…';
          handlers.deleteComment(comment.id);
        });
        actions.append(' ', remove);
      }
      item.appendChild(actions);
    }
    details.appendChild(item);
  }

  const replyLabel = replyButtonLabel(thread);
  const resolve = resolveButton(thread);
  if (replyLabel || resolve) {
    const actions = document.createElement('div');
    actions.className = 'thread-actions';
    if (replyLabel) {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = replyLabel;
      button.addEventListener('click', (event) => {
        event.stopPropagation();
        // シートは Swift 側で開く
        handlers.reply(thread.id);
      });
      actions.appendChild(button);
    }
    if (resolve) {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = resolve.label;
      button.addEventListener('click', (event) => {
        event.stopPropagation();
        // GitHub に反映されたら Swift がスレッドを取り直して描き直すので、それまでは押せなくする
        button.disabled = true;
        button.textContent = '更新中…';
        handlers.setResolved(thread.id, resolve.resolved);
      });
      actions.appendChild(button);
    }
    details.appendChild(actions);
  }
  return details;
}

/** 1 行に付くスレッド (複数可) の注釈 */
export function renderThreads(threads: ThreadPayload[], handlers: ThreadHandlers): HTMLElement {
  const container = document.createElement('div');
  container.className = 'threads';
  for (const thread of threads) container.appendChild(renderThread(thread, handlers));
  return container;
}

/** 現在の行番号がない (outdated の) スレッドをファイルの先頭にまとめて出す */
export function renderOutdatedThreads(threads: ThreadPayload[], handlers: ThreadHandlers): HTMLElement {
  const details = document.createElement('details');
  details.className = 'outdated-threads';
  const summary = document.createElement('summary');
  summary.textContent = `outdated のスレッド (${threads.length})`;
  details.append(summary, renderThreads(threads, handlers));
  return details;
}
