// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  englishFiles,
  englishTarget,
  englishText,
  fullEnglish,
  wantsEnglish,
} from '../../packages/web/src/samstream/english.ts';

const episode = {
  Type: 'Episode',
  Id: 'e3',
  SeriesId: 'orbit',
  ParentIndexNumber: 2,
  IndexNumber: 3,
  ProviderIds: { Imdb: 'tt9999888' },
};
const series = {
  Type: 'Series',
  Id: 'orbit',
  ProviderIds: { Imdb: 'tt9999777' },
};
const target = { imdb: 'tt9999777', episode: { season: 2, episode: 3 } };
const file = (number) =>
  `https://subs5.strem.io/en/download/subencoding-stremio-utf8/src-api/file/${number}`;
const row = { lang: 'eng', season: 2, episode: 3, url: file(10) };

test('LG · search only for full English under Always and respect a deliberate forced choice', () => {
  const prefs = { SubtitleMode: 'Always', SubtitleLanguages: ['eng', 'fra'] };
  assert.ok(wantsEnglish(prefs));
  assert.ok(
    wantsEnglish({
      SubtitleMode: 'Always',
      SubtitleLanguagePreference: 'en-US',
    })
  );
  for (const mode of ['Smart', 'Default', 'None', 'OnlyForced']) {
    assert.ok(!wantsEnglish({ ...prefs, SubtitleMode: mode }));
  }
  assert.ok(!wantsEnglish({ ...prefs, SubtitleTypes: ['signs', 'normal'] }));
  assert.ok(!wantsEnglish({ ...prefs, SubtitleLanguages: ['fra', 'eng'] }));
  assert.ok(fullEnglish('eng', false, 'English SDH'));
  for (const title of [
    'English commentary',
    'Signs & Songs',
    'English forced',
  ]) {
    assert.ok(!fullEnglish('eng', false, title));
  }
  assert.ok(!fullEnglish('eng', true));
  assert.ok(!fullEnglish('fra', false, 'English'));
});

test('LG · use the exact parent IMDb ID, reject partial, multi-episode and mismatched metadata', async () => {
  const find = async (id) => {
    assert.equal(id, 'orbit');
    return series;
  };
  assert.deepEqual(await englishTarget(episode, find), target);
  for (const patch of [
    { Type: 'Program' },
    { IndexNumber: undefined },
    { IndexNumber: 0 },
    { IndexNumberEnd: 4 },
    { ParentIndexNumber: -1 },
    { SeriesId: 'a,b' },
  ])
    assert.equal(await englishTarget({ ...episode, ...patch }, find), null);
  for (const info of [
    { ...series, Id: 'other' },
    { ...series, Type: 'Movie' },
    { ...series, ProviderIds: { Imdb: 'tt9999777?token=foo' } },
    { ...series, ProviderIds: { Imdb: 'movie name' } },
    episode,
    undefined,
  ])
    assert.equal(await englishTarget(episode, async () => info), null);
});

test('LG · filter unrelated, unsafe and partial files, deduplicate and bound retries', () => {
  const bad = [
    { lang: 'fra' },
    { season: 1 },
    { episode: 2 },
    { season: '2e0' },
    { episode: null },
    { episode: true },
    { forced: true },
    { movieReleaseName: 'Commentary' },
    { subtitleFileName: 'Signs only.srt' },
    { url: file(1).replace('https:', 'http:') },
    { url: file(1).replace('subs5.', 'foreign.example/') },
    { url: file(1).replace('subs5.', 'user:pass@subs5.') },
    { url: file('1?Token=value') },
    { url: file('1/../2') },
    { url: file('1#fragment') },
    { url: file('1%2f2') },
  ].map((patch) => ({ ...row, ...patch }));
  assert.deepEqual(englishFiles({ subtitles: bad }, target), []);
  const subtitles = [
    row,
    row,
    { ...row, season: '2', url: file(20) },
    { lang: 'eng', url: file(30) },
    { ...row, url: file(40) },
  ];
  assert.deepEqual(englishFiles({ subtitles }, target), [
    file(10),
    file(20),
    file(30),
  ]);
});

test('LG · keep titles containing Signs or Song while filtering partial subtitle files', () => {
  const subtitles = [
    { ...row, subtitleFileName: 'Signs.2002.en.srt' },
    { ...row, url: file(11), movieReleaseName: 'Song of the Sea' },
    {
      ...row,
      url: file(12),
      subtitleFileName: 'Signs.2002.English.Signs_Only.srt',
    },
    { ...row, url: file(13), subtitleFileName: 'English.Signs.and.Songs.srt' },
    { ...row, url: file(14), subtitleFileName: 'English.Songs-only.srt' },
    { ...row, url: file(15), subtitleFileName: 'en_forced.srt' },
  ];
  assert.deepEqual(englishFiles({ subtitles }, target), [file(10), file(11)]);
});

test('LG · retry a malformed file without sending filenames, user data or episode-specific IMDb IDs', async () => {
  const calls = [];
  const result = await englishText(
    {
      ...episode,
      Path: 'never send',
      Name: 'not a query',
      UserData: { Rating: 4 },
    },
    async () => series,
    () => true,
    async (url) => {
      calls.push(url);
      if (calls.length === 1)
        return JSON.stringify({ subtitles: [row, { ...row, url: file(11) }] });
      return url === file(11) ? 'working' : 'broken';
    },
    (text) => (text === 'working' ? text : null)
  );
  assert.equal(result, 'working');
  assert.deepEqual(calls, [
    'https://opensubtitles-v3.strem.io/subtitles/series/tt9999777:2:3.json',
    file(10),
    file(11),
  ]);
});

test('LG · manual Off cancels each pending stage before the next request or display', async () => {
  for (const cancelAfter of [0, 1, 2, 3]) {
    let calls = 0;
    const result = await englishText(
      episode,
      async () => {
        calls++;
        return series;
      },
      () => calls < cancelAfter,
      async () => {
        calls++;
        return JSON.stringify({ subtitles: [row] });
      },
      () => true
    );
    assert.equal(result, null);
    assert.equal(calls, cancelAfter);
  }
});
