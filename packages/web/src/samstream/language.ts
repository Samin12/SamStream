// SPDX-License-Identifier: AGPL-3.0-only
import type { EngineTrack } from '@/lib/playback/engine';
import type { MediaStream, SourceInfo } from '@/lib/jellyfin/types';
import type { PlaybackPrefs } from '@/lib/jellyfin/user-config';

const UNKNOWN =
  /^(?:und|mul|mis|zxx|multi|dual audio|original|dubbed|unknown|undefined|n\/a)$/i;
const ENGLISH =
  /(?:^|[^\p{L}])(?:english|eng|inglés|inglês|inglese|anglais|englisch|английский|영어|英語|英语|الإنجليزية)(?:$|[^\p{L}])/iu;
const COMMENTARY = /\b(?:commentary|commentaire|kommentar|comentario)\b/i;
const DESCRIPTION =
  /\b(?:audio description|descriptive audio|described video|AD)\b/i;
const PARTIAL = /\b(?:forced|signs?|songs?|forzados?|forcés?)\b/i;

/**
 * A language tag beats a translated label. Use labels only from actual tracks,
 * never a programme title or a release filename. webOS can return empty tags.
 */
export function trackLanguage(tag?: string | null, title?: string | null) {
  const code = tag?.trim();
  if (code && !UNKNOWN.test(code)) {
    if (/^en(?:g)?(?:[-_]|$)/i.test(code) || ENGLISH.test(code)) return 'eng';
    return code;
  }
  if (title && (ENGLISH.test(title) || /^\s*\[?en(?:[-_\s\]]|$)/i.test(title)))
    return 'eng';
  return undefined;
}

type SameLanguage = (code: string, tag: string) => boolean;
type LanguageSource = SourceInfo & { samstreamRank?: number };

function tracksOf(source: SourceInfo, type: 'Audio' | 'Subtitle') {
  return (source.MediaStreams ?? []).filter((s) => s.Type === type);
}

function label(stream: MediaStream) {
  return [stream.Title, stream.DisplayTitle].filter(Boolean).join(' ');
}

/**
 * A source list may contain unordered release-language hints or placeholder
 * streams. Only probed audio rows with the same count may fill in missing TV
 * audio labels by position. Never use hints to select a physical track.
 */
export function audioMetadata(
  source: SourceInfo,
  count: number
): MediaStream[] {
  if (source.aiostreams && source.aiostreams.mediaInfoQuality !== 'probe')
    return [];
  const streams = tracksOf(source, 'Audio');
  return streams.length === count ? streams : [];
}

export function audioFacts(
  track: { label: string; language: string; kind?: string },
  metadata?: MediaStream
) {
  const title = [
    track.kind === 'commentary' && track.kind,
    track.label,
    metadata && (metadata.Title || metadata.DisplayTitle),
  ]
    .filter(Boolean)
    .join(' ');
  return {
    title,
    lang:
      trackLanguage(track.language, track.label) ??
      trackLanguage(metadata?.Language, title),
    visualImpaired:
      track.kind === 'descriptions' ||
      track.kind === 'main-desc' ||
      DESCRIPTION.test(title),
  };
}

/** Keep a matching descriptive mix ahead of unrelated dialogue. */
export function dialoguePool<T extends Pick<EngineTrack, 'lang' | 'title'>>(
  tracks: T[],
  codes: string[],
  same: SameLanguage
) {
  const dialogue = tracks.filter(
    (track) => !COMMENTARY.test(track.title ?? '')
  );
  for (const code of codes) {
    const matches = dialogue.filter((t) => t.lang && same(code, t.lang));
    if (matches.length) return matches;
  }
  return dialogue.length ? dialogue : tracks;
}

// A dialogue match beats an unknown track, which beats a known mismatch.
// Full captions outrank forced-only subtitles within a dialogue tier.
const VOICE = 8;

export function languageRank(
  source: SourceInfo,
  prefs: PlaybackPrefs,
  same: SameLanguage
): number {
  const audio = prefs.AudioLanguages?.[0] ?? prefs.AudioLanguagePreference;
  const sub = prefs.SubtitleLanguages?.[0] ?? prefs.SubtitleLanguagePreference;
  const rows = tracksOf(source, 'Audio');
  const spoken = rows.filter((t) => !COMMENTARY.test(label(t)));
  const voices = spoken.map((t) => trackLanguage(t.Language, t.Title));
  const labels: string[] = source.aiostreams?.languages ?? [];
  const hints = labels.map((value) => trackLanguage(value));
  const match = (value: string | undefined) =>
    !!value && !!audio && same(audio, value);
  const wantVoice =
    audio &&
    audio !== 'OriginalLanguage' &&
    prefs.PlayDefaultAudioTrack !== true;
  const named = voices.some(match);
  const known = voices.length > 0 && voices.every(Boolean);
  let voice = 1;
  if (wantVoice && rows.length && !spoken.length) voice = 0;
  else if (!wantVoice || named || (!known && hints.some(match))) voice = 2;
  else if (known || (hints.length && hints.every(Boolean))) voice = 0;

  let captions = 0;
  if (sub && prefs.SubtitleMode !== 'None') {
    const subtitles = tracksOf(source, 'Subtitle');
    if (!subtitles.length) captions = 1;
    for (const stream of subtitles) {
      const title = label(stream);
      const lang = trackLanguage(stream.Language, title);
      if (!lang) captions = Math.max(captions, 1);
      if (!lang || !same(sub, lang) || COMMENTARY.test(title)) continue;
      const partial = stream.IsForced || PARTIAL.test(title);
      if (prefs.SubtitleMode === 'OnlyForced' && !partial) continue;
      captions = Math.max(captions, partial ? 2 : 3);
    }
  }
  // When lists are otherwise equal, a named track beats a release hint.
  return VOICE * voice + 2 * captions + Number(!!wantVoice && named);
}

export function compareVersions(a: LanguageSource, b: LanguageSource) {
  return (b.samstreamRank ?? VOICE) - (a.samstreamRank ?? VOICE);
}

/** Match a saved version or binge group only within the best language tier. */
export function automaticVersion<T extends LanguageSource>(
  ordered: T[],
  remembered?: T
): T | undefined {
  const first = ordered[0];
  if (!first || (first.samstreamRank ?? VOICE) < VOICE) return undefined;
  return remembered &&
    ordered.includes(remembered) &&
    remembered.samstreamRank === first.samstreamRank
    ? remembered
    : first;
}

/**
 * AudioTrackList also sends 'change' for a selection we just made. Re-pick
 * only when the available choices have changed, not on that echo.
 */
export function tracksChanged(before: EngineTrack[], after: EngineTrack[]) {
  return (
    before.length !== after.length ||
    after.some((track, i) => {
      const prev = before[i];
      return (
        prev.id !== track.id ||
        prev.lang !== track.lang ||
        prev.title !== track.title ||
        prev.type !== track.type ||
        prev.forced !== track.forced ||
        prev.hearingImpaired !== track.hearingImpaired ||
        prev.visualImpaired !== track.visualImpaired ||
        prev.unplayable !== track.unplayable
      );
    })
  );
}

type Picks = { audio: string | null; subtitle: string | null };

/** The two controls are independent. Selecting Off is a manual choice too. */
export function respectManualPicks(
  chosen: Picks,
  manual: Partial<Picks>,
  tracks: Pick<EngineTrack, 'id' | 'type'>[],
  servers: { id: string }[]
): Picks {
  const { audio, subtitle } = manual;
  const keepAudio =
    audio && tracks.some((t) => t.type === 'audio' && t.id === audio);
  const keepSubtitle =
    subtitle === null ||
    (subtitle !== undefined &&
      (tracks.some((t) => t.type === 'subtitle' && t.id === subtitle) ||
        servers.some((t) => t.id === subtitle)));
  return {
    audio: keepAudio ? audio : chosen.audio,
    subtitle: keepSubtitle ? subtitle : chosen.subtitle,
  };
}
