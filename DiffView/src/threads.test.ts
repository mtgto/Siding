import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import type { ThreadPayload } from './protocol.ts';
import { replyButtonLabel, resolveButton, suggestionLineNumbers } from './threads.ts';

function thread(overrides: Partial<ThreadPayload> = {}): ThreadPayload {
  return {
    id: 't1',
    side: 'RIGHT',
    line: 3,
    isResolved: false,
    isOutdated: false,
    canResolve: true,
    hasReplyDraft: false,
    comments: [],
    ...overrides,
  };
}

test('offers to resolve an open thread', () => {
  assert.deepEqual(resolveButton(thread()), { label: '解決済みにする', resolved: true });
});

test('offers to unresolve a resolved thread', () => {
  assert.deepEqual(resolveButton(thread({ isResolved: true })), { label: '未解決に戻す', resolved: false });
});

test('offers nothing for a thread that cannot be resolved', () => {
  assert.equal(resolveButton(thread({ canResolve: false })), null);
});

test('offers a plain reply, or a reply from the draft when Claude wrote one', () => {
  assert.equal(replyButtonLabel(thread()), '返信…');
  assert.equal(replyButtonLabel(thread({ hasReplyDraft: true })), '下書きで返信…');
  assert.equal(replyButtonLabel(thread({ canResolve: false })), null);
});

test('numbers a suggestion from the start of the commented range', () => {
  assert.deepEqual(suggestionLineNumbers(thread({ line: 78 }), 5, 10), {
    deletions: [74, 75, 76, 77, 78],
    additions: [74, 75, 76, 77, 78, 79, 80, 81, 82, 83],
  });
});

test('numbers an empty replacement on a single line', () => {
  assert.deepEqual(suggestionLineNumbers(thread({ line: 3 }), 1, 0), { deletions: [3], additions: [] });
});

test('leaves a suggestion unnumbered when the line is unknown or on the left side', () => {
  assert.equal(suggestionLineNumbers(thread({ line: null }), 1, 1), null);
  assert.equal(suggestionLineNumbers(thread({ side: 'LEFT' }), 1, 1), null);
  assert.equal(suggestionLineNumbers(thread({ line: 2 }), 3, 1), null);
});
