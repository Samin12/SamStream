// SPDX-License-Identifier: AGPL-3.0-only
import { t } from '@lingui/core/macro';
import { toast } from 'sonner';
import type { BaseItemDtoQueryResult } from '@/lib/jellyfin/types';
import type { PlayerOptions } from '@/lib/playback/controller';
import { device, local } from '@/lib/settings/store';
import { parseSubtitle, type SubtitleCue } from '@/lib/subtitles/cues';
import { captionText } from './caption';
import { englishText, wantsEnglish } from './english';

// Never inherit consent from the account, the server or a different viewer.
export const englishLookup = local(
  device<boolean>('samstream.open-subtitles', false)
);

type Caption = { text: string; cues: SubtitleCue[] };
export interface EnglishFinder {
  available(): boolean;
  check(show: (file: Caption) => void): void;
  cancel(): void;
}

function parse(text: string): Caption | null {
  const cues = parseSubtitle(text).filter(
    (c) => Number.isFinite(c.endMs) && c.startMs >= 0 && c.endMs > c.startMs
  );
  return cues.length > 0 && cues.length <= 30_000 ? { text, cues } : null;
}

export function englishFinder(
  { client, item, prefs, source, url }: PlayerOptions,
  automatic: () => boolean
): EnglishFinder | undefined {
  if (
    !__SAMSTREAM_WEBOS__ ||
    !englishLookup.read() ||
    !wantsEnglish(prefs) ||
    !('userId' in client) ||
    typeof client.userId !== 'string' ||
    !('scope' in client) ||
    !client.scope ||
    source.IsInfiniteStream ||
    !url.startsWith('https://') ||
    (item.Type !== 'Episode' && item.Type !== 'Movie')
  )
    return;
  const userId = client.userId;
  let checked = false;
  let stop = () => {};
  const available = () => !checked && automatic() && englishLookup.read();
  const read = (signal: AbortSignal) =>
    englishText(
      item,
      async (id) => {
        const page = await client.get<BaseItemDtoQueryResult>(
          '/Items',
          { userId, Ids: id, Fields: 'ProviderIds', EnableUserData: false },
          signal
        );
        return page.Items?.find((row) => row.Id === id);
      },
      () => !signal.aborted && available(),
      // Use the bounded text reader without the TV service, range header,
      // Jellyfin client, cookies, referrer or any credentials.
      (url) =>
        captionText(
          url,
          (address) =>
            fetch(address, {
              credentials: 'omit',
              redirect: 'error',
              referrerPolicy: 'no-referrer',
              cache: 'no-store',
              signal,
            }),
          signal
        ),
      parse
    );
  return {
    available,
    cancel: () => stop(),
    check(show) {
      stop();
      if (!available()) return;
      const request = new AbortController();
      const finish = (file: Caption | null) => {
        if (request.signal.aborted || !available()) return;
        checked = true;
        if (file) show(file);
        else
          toast.info(t`No full English subtitles found. Try another version.`);
      };
      // Leave time for delayed server and embedded tracks. A manual pick or
      // a new source cancels both the grace period and the provider request.
      const wait = setTimeout(async () => {
        const limit = setTimeout(() => {
          finish(null);
          request.abort();
        }, 10_000);
        try {
          finish(await read(request.signal).catch(() => null));
        } finally {
          clearTimeout(limit);
        }
      }, 1500);
      stop = () => {
        clearTimeout(wait);
        request.abort();
      };
    },
  };
}
