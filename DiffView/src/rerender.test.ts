import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import type { FilePayload } from './protocol.ts';
import { isSameFileContent } from './rerender.ts';

function file(overrides: Partial<FilePayload>): FilePayload {
  return {
    path: 'a.rb',
    previousPath: null,
    baseContent: 'old',
    headContent: 'new',
    isUnchanged: false,
    threads: [],
    outdatedThreads: [],
    ...overrides,
  };
}

test('same path and contents with different threads is the same file content', () => {
  const threads = [
    {
      id: 't1',
      side: 'RIGHT' as const,
      line: 3,
      isResolved: false,
      isOutdated: false,
      canResolve: true,
      hasReplyDraft: false,
      comments: [],
    },
  ];
  assert.equal(isSameFileContent(file({}), file({ threads })), true);
});

test('different path, previous path or contents is not the same file content', () => {
  assert.equal(isSameFileContent(file({}), file({ path: 'b.rb' })), false);
  assert.equal(isSameFileContent(file({}), file({ previousPath: 'old.rb' })), false);
  assert.equal(isSameFileContent(file({}), file({ baseContent: 'older' })), false);
  assert.equal(isSameFileContent(file({}), file({ headContent: null })), false);
});
