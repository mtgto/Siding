import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import { actionButtons, progressLabel } from './findings.ts';
import type { FindingPayload } from './protocol.ts';

function finding(overrides: Partial<FindingPayload> = {}): FindingPayload {
  return {
    id: 'f1',
    severity: 'must',
    title: 'T',
    side: 'RIGHT',
    line: 3,
    startLine: null,
    body: 'B',
    suggestion: null,
    verified: null,
    fixProgress: 'none',
    isStale: false,
    canAskClaude: true,
    ...overrides,
  };
}

test('offers the same actions as the findings list', () => {
  assert.deepEqual(
    actionButtons(finding()).map((b) => [b.action, b.disabled]),
    [
      ['queue', false],
      ['dismiss', false],
      ['discuss', false],
      ['try-fix', false],
    ],
  );
});

test('a stale finding cannot be queued and offers a recheck', () => {
  const buttons = actionButtons(finding({ isStale: true }));
  assert.equal(buttons.find((b) => b.action === 'queue')?.disabled, true);
  assert.equal(buttons.at(-1)?.action, 'recheck');
});

test('Claude actions are disabled while Claude is not running', () => {
  const disabled = actionButtons(finding({ isStale: true, canAskClaude: false }))
    .filter((b) => b.disabled)
    .map((b) => b.action);
  assert.deepEqual(disabled, ['queue', 'discuss', 'try-fix', 'recheck']);
});

test('shows progress only while requested, trying or failed', () => {
  assert.equal(progressLabel(finding()), null);
  assert.equal(progressLabel(finding({ fixProgress: 'verified' })), null);
  assert.equal(progressLabel(finding({ fixProgress: 'trying' })), '修正案を試し中');
  assert.equal(progressLabel(finding({ fixProgress: 'failed' })), '修正案を試せなかった');
});
