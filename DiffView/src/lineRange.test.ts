import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import { contextMenuRange } from './lineRange.ts';

test('without a selection, the clicked line is the range', () => {
  assert.deepEqual(contextMenuRange({ side: 'RIGHT', line: 10 }, null), { side: 'RIGHT', start: 10, end: 10 });
});

test('clicking inside the selection takes the whole selection, even when it was dragged upward', () => {
  const selection = { start: 14, end: 10, side: 'additions' as const };
  assert.deepEqual(contextMenuRange({ side: 'RIGHT', line: 12 }, selection), { side: 'RIGHT', start: 10, end: 14 });
});

test('clicking outside the selection or on the other side takes only the clicked line', () => {
  const selection = { start: 10, end: 14, side: 'deletions' as const };
  assert.deepEqual(contextMenuRange({ side: 'LEFT', line: 20 }, selection), { side: 'LEFT', start: 20, end: 20 });
  assert.deepEqual(contextMenuRange({ side: 'RIGHT', line: 12 }, selection), { side: 'RIGHT', start: 12, end: 12 });
});

test('a selection across both sides is not used as a range', () => {
  const selection = { start: 10, end: 14, side: 'deletions' as const, endSide: 'additions' as const };
  assert.deepEqual(contextMenuRange({ side: 'LEFT', line: 12 }, selection), { side: 'LEFT', start: 12, end: 12 });
});
