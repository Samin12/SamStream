// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHiddenTitles } from '../../packages/web/src/lib/jellyfin/hidden-titles.ts';

function tab(saved) {
  const host = new EventTarget();
  host.localStorage = {
    getItem(key) {
      if (host.blockReads) throw new Error('Storage unavailable');
      return saved.get(key) ?? null;
    },
    setItem(key, value) {
      if (host.blockWrites) throw new Error('Storage full');
      saved.set(key, value);
    },
  };
  const store = createHiddenTitles('viewer', host);
  const notify = (key = 'viewer') =>
    host.dispatchEvent(Object.assign(new Event('storage'), { key }));
  return { host, notify, store };
}

test('edits from two tabs survive a reload, even before storage events arrive', () => {
  const saved = new Map();
  const a = tab(saved);
  const b = tab(saved);
  const detach = a.store.subscribe(() => {});
  a.store.set('movie', 10);
  b.store.set('series', 12);
  const both = new Map([
    ['movie', 10],
    ['series', 12],
  ]);
  assert.deepEqual(tab(saved).store.get(), both);
  a.notify('other viewer');
  assert.equal(a.store.get().has('series'), false);
  a.notify();
  assert.deepEqual(a.store.get(), both);
  b.store.set('movie', null);
  a.notify();
  assert.deepEqual(a.store.get(), new Map([['series', 12]]));
  detach();
  saved.clear();
  a.notify(null);
  assert.equal(a.store.get().size, 1);
  a.store.subscribe(() => {});
  assert.equal(a.store.get().size, 0);
});

test('a blocked write keeps both removals and Undo in memory across remote edits', () => {
  const saved = new Map([['viewer', '{"old":1}']]);
  const a = tab(saved);
  const b = tab(saved);
  a.store.subscribe(() => {});
  a.host.blockWrites = true;
  a.store.set('movie', 2);
  a.store.set('old', null);
  b.store.set('series', 3);
  a.notify();
  assert.deepEqual(
    a.store.get(),
    new Map([
      ['movie', 2],
      ['series', 3],
    ])
  );
  a.host.blockWrites = false;
  a.host.blockReads = true;
  a.store.set('local-only', 4);
  assert.equal(a.store.get().has('local-only'), true);
  assert.equal(tab(saved).store.get().has('local-only'), false);
  a.host.blockReads = false;
  a.store.set('series', null);
  assert.deepEqual(
    tab(saved).store.get(),
    new Map([
      ['movie', 2],
      ['local-only', 4],
    ])
  );
});
