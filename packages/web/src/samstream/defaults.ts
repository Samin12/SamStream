// SPDX-License-Identifier: AGPL-3.0-only
import type { PlaybackPrefs } from '@/lib/jellyfin/user-config';

export const DEFAULT_PLAYBACK: PlaybackPrefs = {
  AudioLanguagePreference: 'eng',
  AudioLanguages: ['eng'],
  AudioTypes: ['main', 'description', 'commentary'],
  PlayDefaultAudioTrack: false,
  SubtitleLanguagePreference: 'eng',
  SubtitleLanguages: ['eng'],
  SubtitleTypes: ['normal', 'sdh', 'forced', 'signs'],
  SubtitleMode: 'Always',
  RememberAudioSelections: false,
  RememberSubtitleSelections: false,
  ListPreferredSubtitlesOnly: false,
  EnableNextEpisodeAutoPlay: true,
};
