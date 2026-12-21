// SPDX-License-Identifier: AGPL-3.0-only

/** One viewer's removals. Storage events can arrive after a second tab has
 * edited a different show, so each write starts from the latest saved map.
 * Keep only failed edits pending, including an Undo that couldn't be saved. */
export function createHiddenTitles(key: string, host = window) {
  const listeners = new Set<() => void>();
  const pending = new Map<string, number | null>();
  let titles = new Map<string, number>();

  function latest() {
    let raw: string | null;
    try {
      raw = host.localStorage.getItem(key);
    } catch {
      return;
    }
    try {
      const parsed = JSON.parse(raw ?? '{}') as Record<string, number>;
      return new Map(
        Object.entries(parsed).filter(([, at]) => Number.isFinite(at))
      );
    } catch {
      return new Map<string, number>();
    }
  }

  function apply(next: Map<string, number>) {
    for (const [id, at] of pending) {
      if (at === null) next.delete(id);
      else next.set(id, at);
    }
    titles = next;
  }

  function refresh(event?: StorageEvent) {
    if (event && event.key !== key && event.key !== null) return;
    const next = latest();
    if (!next) return;
    apply(next);
    listeners.forEach((notify) => notify());
  }

  refresh();
  return {
    get: (): ReadonlyMap<string, number> => titles,
    subscribe(notify: () => void) {
      if (!listeners.size) {
        host.addEventListener('storage', refresh);
        refresh();
      }
      listeners.add(notify);
      return () => {
        listeners.delete(notify);
        if (!listeners.size) host.removeEventListener('storage', refresh);
      };
    },
    set(id: string, at: number | null) {
      const saved = latest();
      if (at === null && !titles.has(id) && !saved?.has(id)) return;
      pending.set(id, at);
      apply(saved ?? new Map(titles));
      if (saved) {
        try {
          host.localStorage.setItem(
            key,
            JSON.stringify(Object.fromEntries(titles))
          );
          pending.clear();
        } catch {
          // Quota or privacy settings may currently prevent saving.
        }
      }
      listeners.forEach((notify) => notify());
    },
  };
}
