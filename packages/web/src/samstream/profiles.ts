// SPDX-License-Identifier: AGPL-3.0-only
import { sha256 } from '@noble/hashes/sha2.js';
import { bytesToHex } from '@noble/hashes/utils.js';

export const MAX_VIEWERS = 6;
export const OWNER = 'main';
export type Viewer = { id: string; name: string; face: number };
export const defaultViewer = (): Viewer => ({
  id: OWNER,
  // eslint-disable-next-line lingui/no-unlocalized-strings -- saved viewer name, editable on the TV
  name: 'My profile',
  face: 0,
});

export function accountKey(base: string, userId: string): string {
  const account = new TextEncoder().encode(JSON.stringify([base, userId]));
  return 'samstream.lg.v1.' + bytesToHex(sha256(account)).slice(0, 32);
}

export const viewerScope = (account: string, viewer: Viewer) =>
  account + '.' + viewer.id;

export function viewerName(input: string): string {
  return input
    .replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, '')
    .trim()
    .replace(/\s+/g, ' ');
}

export function viewersFor(account: string): Viewer[] {
  try {
    const list: Viewer[] = JSON.parse(localStorage.getItem(account) || '[]');
    if (
      !Array.isArray(list) ||
      list[0]?.id !== OWNER ||
      list.length > MAX_VIEWERS ||
      new Set(list.map((v) => v.id)).size !== list.length ||
      !list.every(
        (v) =>
          (v.id === OWNER || /^[a-f0-9]{24}$/.test(v.id)) &&
          typeof v.name === 'string' &&
          viewerName(v.name) &&
          v.name.length <= 20 &&
          Number.isInteger(v.face) &&
          v.face >= 0 &&
          v.face < MAX_VIEWERS
      )
    )
      return [defaultViewer()];
    return list;
  } catch {
    return [defaultViewer()];
  }
}

export function saveViewer(account: string, input: Viewer): Viewer[] {
  const list = viewersFor(account);
  const name = viewerName(input.name);
  if (!name || name.length > 20)
    throw new Error('Use a name with 1 to 20 characters.');
  if (
    list.some(
      (v) => v.id !== input.id && v.name.toLowerCase() === name.toLowerCase()
    )
  )
    throw new Error('That name is already taken. Try another.');
  if (!input.id && list.length >= MAX_VIEWERS)
    throw new Error('This TV already has six profiles.');
  const next = input.id
    ? list.map((v) => (v.id === input.id ? { ...input, name } : v))
    : [
        ...list,
        {
          ...input,
          id: bytesToHex(crypto.getRandomValues(new Uint8Array(12))),
          name,
        },
      ];
  try {
    localStorage.setItem(account, JSON.stringify(next));
  } catch {
    throw new Error(
      'This TV could not save the profile. Check its available storage.'
    );
  }
  return next;
}

/** The server account and every other viewer retain their data. */
export function removeViewer(account: string, id: string): Viewer[] {
  const list = viewersFor(account);
  const removing = list.find((v) => v.id === id && v.id !== OWNER);
  if (!removing) return list;
  const next = list.filter((v) => v !== removing);
  const prefix = viewerScope(account, removing) + ':';
  try {
    const remove: string[] = [];
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i);
      if (key?.startsWith(prefix)) remove.push(key);
    }
    for (const key of remove) localStorage.removeItem(key);
    localStorage.setItem(account, JSON.stringify(next));
  } catch {
    throw new Error('Could not remove the profile. Please try again.');
  }
  return next;
}
