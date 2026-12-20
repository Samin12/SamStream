// SPDX-License-Identifier: AGPL-3.0-only
import type { FetchPastCors } from '@/lib/hosts';

// A complete VTT or SRT, with one extra byte requested to detect truncation.
const MAX_BYTES = 4 * 1024 * 1024;

/** AIOStreams gives paths relative to the Jellyfin mount. Accept a server
 * returning a complete URL too, but only for that same HTTPS origin. */
export function captionAddress(path: string, base: string): string | null {
  if (!path || /[\\\s]/.test(path) || path.startsWith('//')) return null;
  try {
    const mounted = new URL(base).pathname.replace(/\/+$/, '');
    const url = /^[a-z][\w+.-]*:/i.test(path)
      ? new URL(path)
      : path.startsWith(mounted + '/')
        ? new URL(path, base)
        : new URL(path.replace(/^\//, ''), base.replace(/\/+$/, '') + '/');
    return serverCaption(url.href, base) ? url.href : null;
  } catch {
    return null;
  }
}

export function serverCaption(url: string, base?: string): boolean {
  try {
    const target = new URL(url);
    return (
      target.protocol === 'https:' &&
      (!base || target.origin === new URL(base).origin) &&
      !target.username &&
      !target.password &&
      !target.hash
    );
  } catch {
    return false;
  }
}

/**
 * Packaged pages have a file: origin. A remote <track> needs CORS on its
 * parent video, which would also change how the TV fetches the movie.
 * Read only the selected sidecar through the TV's range reader instead.
 */
export async function captionText(
  url: string,
  request: FetchPastCors,
  signal: AbortSignal
): Promise<string> {
  if (signal.aborted || !serverCaption(url))
    throw new Error('Invalid caption request');
  const response = await request(url, {
    headers: { Range: `bytes=0-${MAX_BYTES}` },
  });
  const reader = response.body?.getReader();
  if (!reader) throw new Error('No caption data');
  const cancel = () => void reader.cancel().catch(() => {});
  signal.addEventListener('abort', cancel, { once: true });
  try {
    if (response.status !== 200 && response.status !== 206)
      throw new Error('Caption request failed');
    const range = response.headers.get('content-range');
    const span = range?.match(/^bytes 0-(\d+)\/(\d+)$/i);
    if (
      range &&
      (!span ||
        Number(span[1]) + 1 !== Number(span[2]) ||
        Number(span[2]) > MAX_BYTES)
    )
      throw new Error('Partial captions');
    if (Number(response.headers.get('content-length')) > MAX_BYTES)
      throw new Error('Caption file too large');
    let bytes = 0;
    let text = '';
    const decoder = new TextDecoder();
    while (!signal.aborted) {
      const { value, done } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > MAX_BYTES) throw new Error('Caption file too large');
      text += decoder.decode(value, { stream: true });
    }
    if (signal.aborted || (span && bytes !== Number(span[2])))
      throw new Error('Incomplete captions');
    return text + decoder.decode();
  } finally {
    signal.removeEventListener('abort', cancel);
    cancel();
  }
}
