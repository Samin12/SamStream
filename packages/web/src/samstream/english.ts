// SPDX-License-Identifier: AGPL-3.0-only
import type { BaseItemDto } from '@/lib/jellyfin/types';
import type { PlaybackPrefs } from '@/lib/jellyfin/user-config';
import type { ServerSubtitle } from '@/lib/playback/engine';

type Episode = { season: number; episode: number };
type Target = { imdb: string; episode?: Episode };
type FindItem = (id: string) => Promise<BaseItemDto | undefined>;

// Stremio's official OpenSubtitles v3 add-on. Construct the entire request
// from validated public identifiers. Keep file names and stream URLs local.
const CATALOG = 'https://opensubtitles-v3.strem.io/subtitles/';
const FILE =
  /^https:\/\/subs5\.strem\.io\/en\/download\/subencoding-stremio-utf8\/src-api\/file\/[0-9]{1,16}$/;
const PARTIAL = /\b(?:forced|signs?|songs?|commentary)\b/i;
// A release name also contains the title. "Signs" and "Song of the Sea"
// alone do not describe the kind of captions in that file.
const PARTIAL_FILE =
  /(?:^|[^a-z0-9])(?:forced|commentary|(?:signs?|songs?)[.\s_-]+only|signs?[.\s_-]*(?:&|and|\+)[.\s_-]*songs?)(?:$|[^a-z0-9])/i;
export const ENGLISH_FILE = 'samstream:open-subtitles';

export const fullEnglish = (lang?: string, forced?: boolean, title?: string) =>
  lang === 'eng' && !forced && !PARTIAL.test(title ?? '');

export const fullEnglishFile = ({ lang, stream }: ServerSubtitle) =>
  fullEnglish(
    lang,
    stream.IsForced,
    [stream.Title, stream.DisplayTitle].join(' ')
  );

export const wantsEnglish = (prefs: PlaybackPrefs) =>
  prefs.SubtitleMode === 'Always' &&
  /^en(?:g)?(?:[-_]|$)/i.test(
    prefs.SubtitleLanguages?.[0] ?? prefs.SubtitleLanguagePreference ?? ''
  ) &&
  !['forced', 'signs'].includes(prefs.SubtitleTypes?.[0] ?? '');

/** Never use an episode's own IMDb number in place of its parent show's. */
export async function englishTarget(
  item: BaseItemDto,
  find: FindItem
): Promise<Target | null> {
  const movie = item.Type === 'Movie';
  const id = movie ? item.Id : item.SeriesId;
  if (!id || !/^[\w.:-]{1,256}$/.test(id)) return null;
  let episode: Episode | undefined;
  if (!movie) {
    const season = item.ParentIndexNumber;
    const number = item.IndexNumber;
    if (
      item.Type !== 'Episode' ||
      season == null ||
      !Number.isSafeInteger(season) ||
      season < 0 ||
      season > 9_999 ||
      number == null ||
      !Number.isSafeInteger(number) ||
      number < 1 ||
      number > 99_999 ||
      (item.IndexNumberEnd != null && item.IndexNumberEnd !== number)
    )
      return null;
    episode = { season, episode: number };
  }
  const info =
    movie && (item.ProviderIds?.Imdb || /^tt\d{7,10}$/i.test(id))
      ? item
      : await find(id);
  if (
    info?.Id !== id ||
    (movie ? info.Type !== 'Movie' : info.Type !== 'Series')
  )
    return null;
  const imdb = info.ProviderIds?.Imdb ?? id;
  return typeof imdb === 'string' && /^tt\d{7,10}$/i.test(imdb)
    ? { imdb: imdb.toLowerCase(), episode }
    : null;
}

// The exact request already identifies the episode. When an add-on also
// returns row metadata, it must agree with the season and episode requested.
const matches = (value: unknown, expected: number) =>
  value === undefined ||
  value === expected ||
  (typeof value === 'string' &&
    /^\d+$/.test(value) &&
    Number(value) === expected);

export function englishFiles(response: unknown, target: Target) {
  const rows = (response as { subtitles?: unknown })?.subtitles;
  if (!Array.isArray(rows)) return [];
  const files = new Set<string>();
  for (const row of rows) {
    if (
      !row ||
      (row.lang !== 'eng' && row.lang !== 'en') ||
      typeof row.url !== 'string' ||
      !FILE.test(row.url) ||
      !matches(row.season, target.episode?.season ?? 0) ||
      !matches(row.episode, target.episode?.episode ?? 0) ||
      row.forced ||
      PARTIAL_FILE.test(String(row.subtitleFileName ?? '')) ||
      PARTIAL_FILE.test(String(row.movieReleaseName ?? ''))
    )
      continue;
    files.add(row.url);
    if (files.size === 3) break;
  }
  return [...files];
}

/** Try a small set of files. This also guards each request after a late
 * manual selection, source switch or withdrawal of the viewer's consent. */
export async function englishText<T>(
  item: BaseItemDto,
  find: FindItem,
  allowed: () => boolean,
  read: (url: string) => Promise<string>,
  parse: (text: string) => T | null
): Promise<T | null> {
  if (!allowed()) return null;
  const target = await englishTarget(item, find);
  if (!target || !allowed()) return null;
  const { imdb, episode } = target;
  const query = episode
    ? `series/${imdb}:${episode.season}:${episode.episode}`
    : `movie/${imdb}`;
  const response: unknown = JSON.parse(await read(CATALOG + query + '.json'));
  for (const url of englishFiles(response, target)) {
    if (!allowed()) return null;
    try {
      const text = await read(url);
      if (!allowed()) return null;
      const parsed = parse(text);
      if (parsed !== null) return parsed;
    } catch {
      // One unavailable file does not rule out the other exact matches.
    }
  }
  return null;
}
