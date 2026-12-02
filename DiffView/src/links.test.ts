import assert from 'node:assert/strict';
import { test } from 'vite-plus/test';
import { inPageTargetIDs } from './links.ts';

test('a fragment link targets the id with and without the user-content- prefix', () => {
  assert.deepEqual(inPageTargetIDs('#fn1'), ['fn1', 'user-content-fn1']);
  assert.deepEqual(inPageTargetIDs('#user-content-fnref-1'), ['user-content-fnref-1']);
  assert.deepEqual(inPageTargetIDs('#%E8%A6%8B%E5%87%BA%E3%81%97'), ['見出し', 'user-content-見出し']);
});

test('links to other pages are not in-page links', () => {
  assert.equal(inPageTargetIDs('https://github.com/a/b#fn1'), null);
  assert.equal(inPageTargetIDs('#'), null);
  assert.equal(inPageTargetIDs(null), null);
});
