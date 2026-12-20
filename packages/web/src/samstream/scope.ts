// SPDX-License-Identifier: AGPL-3.0-only
// One app lifetime belongs to one viewer. Switching starts a clean page so
// neither outstanding requests nor a video closing late can cross accounts.
let prefix = '';
let main = true;
let face = 0;

export function activateViewer(
  scope: string,
  primary: boolean,
  avatar: number
): void {
  if (prefix && prefix !== scope + ':')
    throw new Error('A viewer is already active');
  prefix = scope + ':';
  main = primary;
  face = avatar;
}

export const activeFace = () => face;

export function primaryViewer(): boolean {
  return main;
}

/** The device ID and login are intentionally shared only on this installation. */
export function viewerKey(key: string): string {
  if (
    !prefix ||
    key.startsWith(prefix) ||
    key === 'aiostreams-web-device' ||
    key === 'jellyfin_credentials' ||
    key.startsWith('aiostreams-web-signed-out:')
  )
    return key;
  return prefix + key;
}
