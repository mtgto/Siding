import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import type { ThreadPayload } from './protocol.ts';
import { resolveButton } from './threads.ts';

function thread(overrides: Partial<ThreadPayload> = {}): ThreadPayload {
  return { id: 't1', side: 'RIGHT', line: 3, isResolved: false, isOutdated: false, canResolve: true, comments: [], ...overrides };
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
