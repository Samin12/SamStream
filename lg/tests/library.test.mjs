// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DEFAULT_PLAYBACK } from '../../packages/web/src/samstream/defaults.ts';
import { ViewerLibrary } from '../../packages/web/src/samstream/library.ts';

const seconds = 10_000_000;
const accountData = {
  Played: true,
  PlayCount: 4,
  PlayedPercentage: 100,
  IsFavorite: true,
  Rating: 8,
  Likes: false,
  PlaybackPositionTicks: 9 * seconds,
  LastPlayedDate: '2009-10-12T10:15:00.000Z',
};
const items = [
  { Id: 'a', Type: 'Movie', Name: 'Two', CommunityRating: 6 },
  { Id: 'b', Type: 'Movie', Name: 'One', CommunityRating: 8 },
  { Id: 's', Type: 'Series', Name: 'Show', RecursiveItemCount: 3 },
  {
    Id: 'season',
    Type: 'Season',
    SeriesId: 's',
    IndexNumber: 1,
    ChildCount: 2,
  },
  {
    Id: 'e1',
    Type: 'Episode',
    SeriesId: 's',
    SeasonId: 'season',
    ParentIndexNumber: 1,
    IndexNumber: 1,
  },
  {
    Id: 'unavailable',
    Type: 'Episode',
    LocationType: 'Virtual',
    SeriesId: 's',
    ParentIndexNumber: 1,
    IndexNumber: 2,
  },
  {
    Id: 'e2',
    Type: 'Episode',
    SeriesId: 's',
    SeasonId: 'season',
    ParentIndexNumber: 1,
    IndexNumber: 3,
  },
  {
    Id: 'e3',
    Type: 'Episode',
    SeriesId: 's',
    SeasonId: 'season-2',
    ParentIndexNumber: 2,
    IndexNumber: 1,
  },
  {
    Id: 'later',
    Type: 'Episode',
    SeriesId: 's',
    ParentIndexNumber: 2,
    IndexNumber: 2,
    PremiereDate: '2980-01-01',
  },
  { Id: 'channel', Type: 'TvChannel', Name: 'Channel' },
].map((item) => ({
  ...item,
  UserData: accountData,
  RunTimeTicks: 30 * seconds,
  aiostreams: { showWatchedAt: accountData.LastPlayedDate, filler: true },
  MediaSources: [{ Id: 'version-ignored', Path: 'https://media.invalid/path' }],
}));
const episodePath = '/Shows/s/Episodes';
const getIds = (page) => page.Items.map((item) => item.Id);
const report = (ItemId, position) => ({
  ItemId,
  PositionTicks: position * seconds,
  RunTimeTicks: 30 * seconds,
  MediaSourceId: 'version-ignored',
  PlaySessionId: 'session-ignored',
});
const library = () => {
  const data = new Map();
  const calls = [];
  const defaults = DEFAULT_PLAYBACK;
  const storage = {
    setItem: (key, value) => data.set(key, value),
    getItem: (key) => data.get(key) ?? null,
  };
  const send = async (method, path, init = {}) => {
    const { query = {} } = init;
    calls.push({ method, path, query, body: init.body });
    if (method === 'GET' && path === '/Items') {
      let results = query.Ids
        ? items
            .filter((item) => query.Ids.split(',').includes(item.Id))
            .reverse()
        : items.filter((item) => !query.ParentId || item.Type === 'Movie');
      if (query.Filters === 'IsUnplayed') results = [];
      const start = Number(query.StartIndex ?? 0);
      return {
        Items: results.slice(start, start + (query.Limit ?? 50)),
        TotalRecordCount: results.length,
      };
    }
    if (path === episodePath)
      return { Items: items.filter((item) => item.Type === 'Episode') };
    if (path === '/Items/a/Similar')
      return { Items: [{ ...items[0], Children: [items[4]] }] };
    if (path === '/Items/a/PlaybackInfo')
      return { MediaSources: items[0].MediaSources };
    if (path === '/QuickConnect/Enabled' || path === '/QuickConnect/Authorize')
      return true;
    if (path === '/Sessions/Playing/Stopped' || path === '/UserFavoriteItems/a')
      return 'synced';
    throw new Error('Unexpected server request: ' + method + ' ' + path);
  };
  function viewer(scope, primary = false) {
    const app = new ViewerLibrary({
      scope,
      userId: 'actor',
      primary,
      storage,
      send,
      defaults,
    });
    return {
      get: (path, query) => app.request('GET', path, { query }),
      post: (path, body, query) => app.request('POST', path, { body, query }),
      remove: (path, query) => app.request('DELETE', path, { query }),
    };
  }
  return {
    data,
    calls,
    viewer,
    owner: viewer('primary', true),
    guest: viewer('local'),
  };
};

test('every viewer gets independent local display and English playback preferences', async () => {
  const { owner, guest, viewer, calls } = library();
  const show = '/DisplayPreferences/aiostreams-web-tracks';
  for (const client of [owner, guest]) {
    const me = await client.get('/Users/Me');
    assert.equal(me.Id, 'actor');
    assert.deepEqual(me.Configuration.AudioLanguages, ['eng']);
    assert.equal(me.Configuration.PlayDefaultAudioTrack, false);
    assert.deepEqual(me.Configuration.SubtitleLanguages, ['eng']);
    assert.equal(me.Configuration.SubtitleMode, 'Always');
    assert.equal(me.Configuration.AudioTypes[0], 'main');
    assert.equal(me.Configuration.SubtitleTypes[0], 'normal');
    assert.deepEqual(await client.get(show), { CustomPrefs: {} });
  }
  await owner.post('/Users/Configuration', {
    AudioLanguages: ['fra'],
    customSecret: 'omit',
  });
  await owner.post(show, { CustomPrefs: { s: 'fra|off' } });
  await guest.post('/Users/actor/Configuration', { SubtitleMode: 'None' });
  await guest.post(show, { CustomPrefs: { s: 'eng|off' } });
  assert.deepEqual(
    (await viewer('primary', true).get('/Users/Me')).Configuration,
    { ...DEFAULT_PLAYBACK, AudioLanguages: ['fra'] }
  );
  assert.deepEqual(await viewer('local').get('/Users/actor/Configuration'), {
    ...DEFAULT_PLAYBACK,
    SubtitleMode: 'None',
  });
  assert.equal((await guest.get(show)).CustomPrefs.s, 'eng|off');
  assert.equal((await owner.get(show)).CustomPrefs.s, 'fra|off');
  assert.deepEqual(await guest.get(show, { userId: 'other-user' }), {
    CustomPrefs: {},
  });
  assert.deepEqual(calls, []);
});

test('primary uses the account for progress, favorites and Quick Connect, without inheriting guest edits', async () => {
  const { owner, guest, calls } = library();
  assert.equal(
    await owner.post('/Sessions/Playing/Stopped', report('a', 16)),
    'synced'
  );
  assert.equal(await owner.post('/UserFavoriteItems/a'), 'synced');
  assert.equal(await owner.get('/QuickConnect/Enabled'), true);
  assert.equal(await owner.post('/QuickConnect/Authorize'), true);
  assert.equal(await guest.get('/QuickConnect/Enabled'), false);
  assert.deepEqual(getIds(await guest.get('/UserItems/Resume')), []);
  assert.deepEqual(
    getIds(await guest.get('/Items', { Filters: 'IsFavorite' })),
    []
  );
  assert.equal(calls.length, 4);
});

test('nested user data is replaced without mutating a shared source response', async () => {
  const { owner, guest } = library();
  const {
    Items: [movie],
  } = await guest.get('/Items/a/Similar');
  for (const item of [movie, movie.Children[0]]) {
    assert.equal(item.UserData.Played, false);
    assert.equal(item.UserData.IsFavorite, false);
    assert.equal(item.UserData.PlayCount, 0);
    assert.equal(item.UserData.PlaybackPositionTicks, 0);
    assert.equal(item.UserData.LastPlayedDate, null);
    assert.equal(item.UserData.Rating, null);
    assert.equal(item.aiostreams.showWatchedAt, undefined);
    assert.equal(item.aiostreams.filler, true);
  }
  const {
    Items: [original],
  } = await owner.get('/Items/a/Similar');
  assert.equal(original.Children[0].UserData.PlayCount, 4);
  assert.equal(original.aiostreams.showWatchedAt, accountData.LastPlayedDate);
});

test('favorites, filters, ordering, counts and rating changes stay with the viewer', async () => {
  const { guest, viewer, calls } = library();
  const others = viewer('separate');
  await guest.get('/Items');
  for (const id of ['a', 's', 'b', 'channel'])
    await guest.post('/UserFavoriteItems/' + id);
  const options = {
    IncludeItemTypes: 'Movie,Series',
    Filters: 'IsFavorite',
    SortOrder: 'Descending',
  };
  assert.deepEqual(getIds(await guest.get('/Items', options)), ['b', 's', 'a']);
  assert.deepEqual(
    getIds(await guest.get('/LiveTv/Channels', { IsFavorite: true })),
    ['channel']
  );
  assert.deepEqual(
    getIds(
      await guest.get('/Items', {
        ...options,
        SortBy: 'SortName',
        SortOrder: 'Ascending',
      })
    ),
    ['b', 's', 'a']
  );
  assert.deepEqual(
    getIds(
      await guest.get('/Items', {
        ...options,
        SortBy: 'CommunityRating,SortName',
        Limit: 1,
      })
    ),
    ['b']
  );
  assert.deepEqual(
    getIds(await guest.get('/Items', { ...options, Limit: 1, StartIndex: 1 })),
    ['s']
  );
  assert.equal(
    (await guest.get('/Items', { ...options, Limit: 0 })).TotalRecordCount,
    3
  );
  assert.deepEqual(getIds(await others.get('/Items', options)), []);
  await guest.post('/UserItems/a/UserData', { Rating: 9 });
  await guest.post('/UserItems/a/Rating', undefined, { Likes: false });
  const data = (await viewer('local').get('/Items', { Ids: 'a' })).Items[0]
    .UserData;
  assert.equal(data.Rating, 9);
  assert.equal(data.Likes, false);
  await guest.remove('/UserItems/a/Rating');
  await guest.remove('/UserFavoriteItems/a');
  const cleared = (await guest.get('/Items', { Ids: 'a' })).Items[0].UserData;
  assert.equal(cleared.Rating, null);
  assert.equal(cleared.IsFavorite, false);
  assert.ok(
    calls.every(
      (call) =>
        call.method === 'GET' && !call.query.Filters && !call.query.IsFavorite
    )
  );
});

test('catalog filters use viewer activity rather than account watch state', async () => {
  const { guest, calls } = library();
  await guest.get('/Items');
  await guest.post('/UserPlayedItems/a');
  const scoped = { ParentId: 'movies', Filters: 'IsUnplayed' };
  assert.deepEqual(getIds(await guest.get('/Items', scoped)), ['b']);
  assert.deepEqual(getIds(await guest.get('/Items', { Filters: 'IsPlayed' })), [
    'a',
  ]);
  await guest.remove('/UserPlayedItems/a');
  assert.deepEqual(getIds(await guest.get('/Items', scoped)), ['a', 'b']);
  assert.ok(
    calls.every((call) => call.method === 'GET' && !call.query.Filters)
  );
});

test('late stop after a profile switch and fresh clients keep the right position and no transport data', async () => {
  const { guest, viewer, data, calls } = library();
  await guest.get('/Items', { Ids: 'a' });
  await guest.post('/Sessions/Playing', report('a', 0));
  await guest.post('/Sessions/Playing/Progress', report('a', 7));
  const other = viewer('other');
  await other.post('/Sessions/Playing/Progress', report('a', 3));
  await guest.post('/Sessions/Playing/Stopped', report('a', 16));
  await guest.post('/Sessions/Playing', report('a', 0));
  const resume = await viewer('local').get('/UserItems/Resume');
  assert.deepEqual(getIds(resume), ['a']);
  assert.equal(resume.Items[0].UserData.PlaybackPositionTicks, 16 * seconds);
  assert.equal(
    (await other.get('/UserItems/Resume')).Items[0].UserData
      .PlaybackPositionTicks,
    3 * seconds
  );
  const history = await guest.get('/AIOStreams/History');
  assert.equal(history.items[0].positionMs, 16000);
  assert.equal(history.items[0].durationMs, 30000);
  assert.doesNotMatch(
    [...data.values()].join(),
    /media\.invalid|MediaSources|session-ignored|version-ignored|2009-10-12/
  );
  assert.ok(
    calls.every((call) => call.method === 'GET' && call.path === '/Items')
  );
  await guest.post('/UserItems/a/UserData', { PlaybackPositionTicks: 0 });
  assert.deepEqual(getIds(await guest.get('/UserItems/Resume')), []);
});

test('a show resumes its own unfinished episode, moves across seasons and skips unavailable items', async () => {
  const { guest, viewer, calls } = library();
  const target = { SeriesId: 's', Limit: 1 };
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp')), []);
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp', target)), ['e1']);
  await guest.post('/Sessions/Playing/Progress', report('e1', 10));
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp', target)), ['e1']);
  assert.deepEqual(
    getIds(await guest.get('/Shows/NextUp', { EnableResumable: false })),
    []
  );
  await guest.post('/Sessions/Playing/Stopped', report('e1', 30));
  assert.deepEqual(getIds(await viewer('local').get('/Shows/NextUp')), ['e2']);
  await guest.post('/UserPlayedItems/e2');
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp', target)), ['e3']);
  await guest.post('/UserPlayedItems/e3');
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp', target)), []);
  assert.deepEqual(getIds(await guest.get('/UserItems/Resume')), []);
  assert.ok(
    calls.every(
      (call) =>
        call.method === 'GET' && [episodePath, '/Items'].includes(call.path)
    )
  );
});

test('unavailable guest actions stay closed and source requests still use the catalog', async () => {
  const { guest, calls } = library();
  const info = await guest.post('/Items/a/PlaybackInfo', { UserId: 'actor' });
  assert.deepEqual(info.MediaSources, items[0].MediaSources);
  assert.equal(calls[0].body.UserId, 'actor');
  for (const forbidden of [
    '/QuickConnect/Authorize',
    '/AIOStreams/Token',
    '/Sessions/Capabilities/Full',
    '/Playlists',
    '/Users/Update',
    '/AnyFutureMutation',
  ]) {
    await assert.rejects(guest.post(forbidden), /Unavailable/);
  }
  await assert.rejects(guest.get('/AIOStreams/History/Export'), /Unavailable/);
  await assert.rejects(guest.remove('/Items/a'), /Unavailable/);
  await assert.rejects(
    guest.post(
      '/Sessions/Playing/Stopped',
      report('https://invalid.example/', 16)
    ),
    /Unavailable/
  );
  assert.deepEqual(await guest.get('/Sessions'), []);
  assert.deepEqual(await guest.get('/AIOStreams/Activity'), {
    users: [],
    sessions: [],
  });
  assert.deepEqual(
    getIds(await guest.get('/Items', { IncludeItemTypes: 'Playlist' })),
    []
  );
  assert.deepEqual(
    getIds(await guest.get('/Items', { MinPremiereDate: '2026-01-01' })),
    []
  );
  assert.deepEqual(getIds(await guest.get('/Shows/Upcoming')), []);
  assert.equal(calls.length, 1);
});

test('marking a season, a series or through an episode updates only aired local episodes', async () => {
  const { guest, owner, calls } = library();
  const state = async (id) =>
    (await guest.get('/Items', { Ids: id })).Items[0].UserData;
  await guest.get('/Items');
  await guest.post('/UserFavoriteItems/s');
  await guest.post('/UserPlayedItems/season');
  assert.equal((await state('season')).Played, true);
  assert.equal((await state('s')).UnplayedItemCount, 1);
  assert.equal((await state('unavailable')).Played, false);
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp')), ['e3']);
  await guest.remove('/UserPlayedItems/season');
  assert.deepEqual(getIds(await guest.get('/Shows/NextUp')), []);
  await guest.post('/AIOStreams/PlayedUpTo/e2');
  assert.equal((await state('e1')).Played, true);
  assert.equal((await state('e3')).Played, false);
  await guest.post('/UserPlayedItems/s');
  assert.equal((await state('s')).Played, true);
  assert.equal((await state('later')).Played, false);
  await guest.remove('/UserPlayedItems/s');
  assert.equal((await state('s')).Played, false);
  assert.equal((await state('s')).IsFavorite, true);
  assert.equal(
    (await owner.get('/Items', { Ids: 's' })).Items[0].UserData.Played,
    true
  );
  assert.ok(calls.every((call) => call.method === 'GET'));
});

test('an unlisted episode can save a late report synchronously and resolve metadata on the next launch', async () => {
  const { guest, viewer, calls } = library();
  await guest.post('/Sessions/Playing/Stopped', report('e1', 30));
  assert.equal(calls.length, 0);
  const fresh = viewer('local');
  assert.deepEqual(getIds(await fresh.get('/Shows/NextUp')), ['e2']);
  assert.deepEqual(
    getIds(
      await fresh.get('/Items', {
        Filters: 'IsPlayed',
        IncludeItemTypes: 'Movie',
      })
    ),
    []
  );
  assert.ok(calls.every((call) => call.method === 'GET'));
});

test('clearing local history retains both the favorite and another viewer’s position', async () => {
  const { guest, viewer, calls } = library();
  await guest.get('/Items');
  const other = viewer('another');
  await guest.post('/UserFavoriteItems/b');
  await guest.post('/Sessions/Playing/Stopped', report('b', 12));
  await guest.post('/Sessions/Playing/Stopped', report('a', 24));
  await other.post('/Sessions/Playing/Stopped', report('a', 3));
  assert.equal(
    (await guest.post('/AIOStreams/History/Clear', { itemKeys: ['a'] }))
      .cleared,
    1
  );
  assert.deepEqual(getIds(await guest.get('/UserItems/Resume')), ['b']);
  assert.equal((await guest.post('/AIOStreams/History/Clear')).cleared, 1);
  assert.deepEqual(getIds(await guest.get('/UserItems/Resume')), []);
  assert.deepEqual(getIds(await other.get('/UserItems/Resume')), ['a']);
  assert.deepEqual(
    getIds(await guest.get('/Items', { Filters: 'IsFavorite' })),
    ['b']
  );
  assert.ok(calls.every((call) => call.method === 'GET'));
});

test('malformed or unavailable local storage never falls through to owner history or remote edits', async () => {
  const { data, guest, owner, calls } = library();
  data.set('local:library', '{invalid');
  await assert.rejects(guest.get('/UserItems/Resume'));
  await assert.rejects(guest.post('/UserFavoriteItems/a'));
  await assert.rejects(owner.post('/Users/Update'));
  await assert.rejects(guest.post('/Items/../PlaybackInfo'));
  assert.equal(data.get('local:library'), '{invalid');
  assert.deepEqual(calls, []);
});

test('alternate Jellyfin query casing cannot ask the server for account activity', async () => {
  const { guest, calls } = library();
  for (const query of [
    { filters: 'isfavorite' },
    { isplayed: true },
    { IsFaVoRiTe: 'true' },
    { isFavorite: '1' },
    { isFavorite: 'TRUE' },
    { includeItemTypes: 'playlist' },
  ]) {
    assert.deepEqual(getIds(await guest.get('/Items', query)), []);
  }
  assert.deepEqual(
    getIds(await guest.get('/LiveTv/Channels', { isFavorite: true })),
    []
  );
  assert.deepEqual(calls, []);
});
