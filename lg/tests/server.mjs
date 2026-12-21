// SPDX-License-Identifier: AGPL-3.0-only
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { root } from '../verify.mjs';
import { vp9, compatibleClips } from './compat.mjs';

// An isolated TV library. No external sites, profiles or service credentials.
export const base = 'https://tv.test/jellyfin';
const clips = vp9 ? compatibleClips() : null;
const media = (path) => readFileSync(join(root, 'apple', path));
const demo = (name) => media('DemoResources/demo-' + name);
const fixture = (ext) =>
  media('IntegrationTests/Fixtures/demo-languages.' + ext);
const duration = 300_000_000;
const titles = [
  ['moon', 'Earthbound', 'A camera dives over the Moon and returns to Earth.'],
  ['flare', 'Fireline', 'Above the roiling surface of the Sun.'],
  ['pole', 'Northern Skies', 'Color dances over the night side of our planet.'],
  ['disk', 'Lightfall', 'Light curves around a black hole.'],
  ['night', 'Night Atlas', 'Across Earth after sunset.'],
  ['mars', 'Red Planet', 'Flying past the mountains of Mars.'],
  ['rising', 'Earthrise', 'The Earth as seen from the lunar surface.'],
];
const films = titles.map(([Id, Name, Overview]) => ({
  Id,
  Name,
  Overview,
  Type: 'Movie',
  MediaType: 'Video',
  ProductionYear: 2025,
  Genres: ['Spaceflight', 'Documentary'],
  RunTimeTicks: duration,
  ImageTags: { Primary: Id },
  BackdropImageTags: [Id],
  UserData: { IsFavorite: Id === 'flare', Played: false },
}));
const series = {
  ...films[0],
  Id: 'orbit',
  Name: 'Worlds in Motion',
  Type: 'Series',
  ChildCount: 1,
  IsFolder: true,
};
const season = {
  Id: 'season',
  SeriesId: series.Id,
  Type: 'Season',
  Name: 'Season 1',
  IndexNumber: 1,
  ChildCount: 2,
  IsFolder: true,
};
const episodes = films.slice(0, 2).map((film, i) => ({
  ...film,
  Id: 'episode' + (i + 1),
  IndexNumber: i + 1,
  ParentIndexNumber: 1,
  SeriesId: series.Id,
  SeriesName: series.Name,
  SeasonId: season.Id,
  Type: 'Episode',
}));
const all = [...films, series, season, ...episodes];

export function versions(style = 'mkv') {
  const version = (Id, Name, lang) => ({
    Id,
    Name,
    Type: 'Default',
    Container: style === 'vtt' ? 'mp4' : style,
    Protocol: 'Http',
    Path:
      'https://tv.test/clip/' + Id + '.' + (style === 'vtt' ? 'mp4' : style),
    SupportsDirectPlay: true,
    RunTimeTicks: duration,
    MediaStreams: [
      {
        Index: 0,
        Type: 'Video',
        Codec: vp9 ? 'vp9' : 'h264',
        Width: 1280,
        Height: 720,
      },
      { Index: 1, Type: 'Audio', Codec: vp9 ? 'opus' : 'aac', Language: lang },
      {
        Index: 2,
        Type: 'Subtitle',
        Language: lang,
        Codec: style === 'vtt' ? 'vtt' : 'srt',
        IsExternal: style === 'vtt',
        ...(style === 'vtt'
          ? {
              DeliveryMethod: 'External',
              DeliveryUrl:
                '/Videos/moon/' + Id + '/Subtitles/1000/0/Stream.vtt',
            }
          : {}),
      },
    ],
    aiostreams: {
      id: Id,
      index: Id === 'preferred' ? 1 : 0,
      languages: [lang === 'eng' ? 'English' : 'French'],
    },
  });
  return [
    version('other', 'French original', 'fra'),
    version('preferred', 'English · Full captions', 'eng'),
  ];
}

export async function server(page) {
  const api = {
    requests: [],
    unknown: [],
    writes: [],
    files: [],
    authorized: false,
    style: 'mkv',
    fail: false,
    disable: false,
    stale: false,
    single: false,
    empty: false,
    frenchOnly: false,
    badCaption: false,
    resumeEpisode: false,
    nextEpisode: false,
  };
  await page.route('https://tv.test/**', async (route) => {
    const request = route.request(),
      method = request.method(),
      url = new URL(request.url());
    const path = url.pathname.replace(/^\/jellyfin/, ''),
      query = url.searchParams;
    const headers = {
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': '*',
      'Access-Control-Allow-Methods': 'GET,POST,DELETE,OPTIONS',
      'Access-Control-Expose-Headers':
        'content-range,content-length,accept-ranges',
    };
    const json = (data, status = 200) =>
      route.fulfill({ status, headers, json: data });
    const reply = (Items) =>
      json({ Items, TotalRecordCount: Items.length, StartIndex: 0 });
    if (method === 'OPTIONS') return route.fulfill({ status: 204, headers });
    const requestBody = request.postData()?.startsWith('{')
      ? request.postDataJSON()
      : undefined;
    const log = {
      method,
      path,
      media: requestBody?.MediaSourceId,
      skipSubtitles: requestBody?.SkipSubtitles === true,
      refresh: requestBody?.Refresh === true,
    };
    api.requests.push(log);
    if (api.fail) return route.abort();
    const user = {
      Id: 'viewer',
      Name: 'Fixture',
      Configuration: { AudioLanguagePreference: 'fra', SubtitleMode: 'None' },
    };
    if (path === '/QuickConnect/Initiate')
      return api.disable
        ? json({}, 403)
        : json({ Secret: 'fixture', Code: '012345' });
    if (path === '/QuickConnect/Connect')
      return json({ Authenticated: api.authorized });
    if (path === '/Users/AuthenticateWithQuickConnect')
      return json({ User: user, AccessToken: 'fixture', ServerId: 'test' });
    if (path === '/System/Info/Public')
      return json({
        ServerName: 'Demo',
        Version: '1',
        aiostreams: {
          features: {
            versions: 1,
            genreRequired: 1,
            users: 1,
            history: 1,
            refreshVersions: 1,
          },
        },
      });
    if (path === '/Users/Me') return api.stale ? json({}, 401) : json(user);
    if (path === '/QuickConnect/Enabled') return json(true);
    if (path === '/UserViews')
      return reply([
        {
          Name: 'Movies',
          Id: 'movies',
          Type: 'CollectionFolder',
          CollectionType: 'movies',
        },
        {
          Name: 'TV Shows',
          Id: 'shows',
          Type: 'CollectionFolder',
          CollectionType: 'tvshows',
        },
      ]);
    if (path === '/UserItems/Resume')
      return reply([
        ...(api.resumeEpisode
          ? [
              {
                ...episodes[0],
                UserData: {
                  PlaybackPositionTicks: 60_000_000,
                  PlayedPercentage: 20,
                  LastPlayedDate: '2025-04-21T18:12:00.000Z',
                },
              },
            ]
          : []),
        {
          ...films[5],
          UserData: { PlaybackPositionTicks: 95_000_000, PlayedPercentage: 32 },
        },
      ]);
    if (path === '/Shows/NextUp')
      return reply(
        api.nextEpisode
          ? [
              {
                ...episodes[1],
                aiostreams: { showWatchedAt: '2025-04-21T18:12:00.000Z' },
              },
            ]
          : []
      );
    if (path === '/Genres') return reply([]);
    if (path === '/Shows/orbit/Seasons') return reply([season]);
    if (path === '/Shows/orbit/Episodes') return reply(episodes);
    if (path === '/Search/Hints') return json({ SearchHints: [] });
    if (path === '/Items') {
      const ids = query.get('Ids')?.split(',');
      let items = ids
        ? all.filter((m) => ids.includes(m.Id))
        : query.get('ParentId') === 'movies'
          ? films
          : query.get('ParentId') === 'shows'
            ? [series]
            : [...films, series];
      if (query.get('Filters')?.includes('IsFavorite'))
        items = items.filter((m) => m.UserData?.IsFavorite);
      if (query.has('IncludeItemTypes'))
        items = items.filter((m) =>
          query.get('IncludeItemTypes').split(',').includes(m.Type)
        );
      if (query.has('SearchTerm'))
        items = items.filter((m) =>
          m.Name.toLowerCase().includes(query.get('SearchTerm').toLowerCase())
        );
      return reply(items);
    }
    if (path.endsWith('/PlaybackInfo')) {
      const available = versions(api.style);
      const list = api.frenchOnly
        ? available.slice(0, 1)
        : api.single
          ? available.slice(-1)
          : available;
      // AIOStreams returns add-on tracks after the first lightweight listing.
      if (log.skipSubtitles) {
        for (const item of list)
          item.MediaStreams = item.MediaStreams.filter((s) => !s.IsExternal);
      } else if (api.style === 'vtt') {
        await new Promise((resolve) => setTimeout(resolve, 850));
      }
      return json({
        PlaySessionId: 'sample',
        MediaSources: api.empty
          ? []
          : log.media
            ? list.filter((v) => v.Id === log.media)
            : list,
      });
    }
    if (
      path.startsWith('/MediaSegments/') ||
      path.endsWith('/Similar') ||
      path.startsWith('/Shows/Upcoming')
    )
      return reply([]);
    if (path.includes('/Images/')) {
      const which = path.split('/')[2];
      const id = films.some((f) => f.Id === which) ? which : 'moon';
      if (!/\/(Backdrop|Primary|Thumb)/.test(path)) return json({}, 404);
      return route.fulfill({
        contentType: 'image/jpeg',
        headers,
        body: demo(
          id + (path.includes('Primary') ? '-poster.jpg' : '-backdrop.jpg')
        ),
      });
    }
    if (path.startsWith('/clip/') || path.includes('/Subtitles/')) {
      const ext = path.split('.').pop(),
        file = path.includes('/Subtitles/');
      if (file && api.badCaption) return json({}, 404);
      const bytes = file
        ? demo('moon.vtt')
        : clips
          ? clips[api.style]
          : api.style === 'vtt'
            ? demo('moon-hd.mp4')
            : fixture(ext);
      const range = request.headers().range?.match(/^bytes=(\d+)-(\d*)$/);
      const first = Number(range?.[1] || 0),
        last = Math.min(
          bytes.length - 1,
          Number(range?.[2] || bytes.length - 1)
        );
      api.files.push({ path, range: !!range });
      if (first >= bytes.length) return route.fulfill({ status: 416, headers });
      const body = bytes.subarray(first, last + 1);
      return route.fulfill({
        status: range ? 206 : 200,
        headers: {
          ...headers,
          'Accept-Ranges': 'bytes',
          'Content-Length': String(body.length),
          ...(range
            ? {
                'Content-Range':
                  'bytes ' + first + '-' + last + '/' + bytes.length,
              }
            : {}),
        },
        contentType: file
          ? 'text/vtt'
          : ext === 'mkv'
            ? 'video/x-matroska'
            : 'video/mp4',
        body,
      });
    }
    if (method !== 'GET') {
      api.writes.push(path);
      return json({});
    }
    api.unknown.push(path);
    return json({}, 404);
  });
  return api;
}
