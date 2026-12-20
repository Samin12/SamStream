// SPDX-License-Identifier: AGPL-3.0-only
import type { JellyfinClient, Query } from '@/lib/jellyfin/client';
import type {
  BaseItemDto as Item,
  BaseItemDtoQueryResult as Page,
  HistoryEntry,
} from '@/lib/jellyfin/types';
import type { PlaybackPrefs } from '@/lib/jellyfin/user-config';

type RequestArgs = Parameters<JellyfinClient['request']>;
type Method = RequestArgs[0];
type Init = NonNullable<RequestArgs[2]>;
type Options = {
  scope: string;
  userId: string;
  primary: boolean;
  defaults: PlaybackPrefs;
  storage: Pick<Storage, 'getItem' | 'setItem'>;
  send: (...args: RequestArgs) => Promise<unknown>;
};

// Only the media identity, episode relationship, duration and local edits
// survive a restart. Never save the response, a stream URL or session token.
type Facts = {
  id: string;
  kind?: Item['Type'];
  series?: string;
  season?: string;
  duration?: number;
};
type Entry = Facts & {
  favorite?: number;
  at?: number;
  position?: number;
  plays?: number;
  rating?: number;
  likes?: boolean;
};
type Rows = Map<string, Entry>;
// eslint-disable-next-line lingui/no-unlocalized-strings -- Jellyfin item type identifiers
const KINDS = new Set(['Series', 'Season', 'Episode', 'Movie', 'TvChannel']);
const TICKS_PER_MS = 10_000;
const safeId = (value: unknown): value is string =>
  typeof value === 'string' &&
  /^[\w.:-]{1,256}$/.test(value) &&
  value !== '.' &&
  value !== '..';
const ticks = (value: unknown) =>
  typeof value === 'number' && Number.isFinite(value) && value > 0
    ? Math.round(value)
    : 0;
const list = (value: unknown) =>
  String(value ?? '')
    .split(',')
    .map((part) => part.trim())
    .filter(Boolean);
/* eslint-disable lingui/no-unlocalized-strings -- Jellyfin query parameter names */
const viewerFields = new Map(
  [
    'Filters',
    'IsPlayed',
    'IsFavorite',
    'ParentId',
    'SeriesId',
    'Ids',
    'IncludeItemTypes',
    'MinPremiereDate',
    'MaxPremiereDate',
    'EnableFavoriteSorting',
    'EnableResumable',
    'StartIndex',
    'Limit',
    'SortOrder',
    'SortBy',
  ].map((name) => [name.toLowerCase(), name])
);
/* eslint-enable lingui/no-unlocalized-strings */
const enabled = (value: unknown) => /^(1|true)$/i.test(String(value));
const isPlaying = (r: Entry) => !!r.position && !r.plays;
const notAvailable = () => new Error('Unavailable for this TV profile');
const live = (e: Item) =>
  e.ParentIndexNumber !== 0 &&
  e.LocationType !== 'Virtual' &&
  !(Date.parse(e.PremiereDate ?? '') > Date.now());
const limited = (query: Query) => {
  const start = Math.max(0, Number(query.StartIndex) || 0);
  const limit = Math.max(0, Number(query.Limit ?? Infinity));
  return { start, end: start + limit };
};
function page(items: Item[], query: Query): Page {
  const { start, end } = limited(query);
  return {
    Items: items.slice(start, end),
    TotalRecordCount: items.length,
    StartIndex: start,
  };
}

function userData(id: string, row?: Entry): NonNullable<Item['UserData']> {
  const position = row?.position ?? 0;
  return {
    Key: id,
    ItemId: id,
    PlaybackPositionTicks: position,
    PlayCount: row?.plays ?? 0,
    Played: !!row?.plays,
    PlayedPercentage: row?.plays
      ? 100
      : row?.duration
        ? (100 * position) / row.duration
        : 0,
    IsFavorite: !!row?.favorite,
    LastPlayedDate: row?.at ? new Date(row.at).toISOString() : null,
    Rating: row?.rating ?? null,
    Likes: row?.likes ?? null,
  };
}

function recordPosition(row: Entry, position: number, at: number) {
  row.at = at;
  if (row.duration && position >= row.duration) {
    row.position = 0;
    row.plays = row.plays || 1;
  } else {
    row.position = position;
    row.plays = 0;
    if (!position) delete row.at;
  }
}

function matches(row: Entry, filters: string[]) {
  return filters.every((f) => {
    if (f === 'isfavorite') return !!row.favorite;
    if (f === 'isplayed') return !!row.plays;
    if (f === 'isunplayed') return !row.plays;
    if (f === 'isresumable') return isPlaying(row);
    return true;
  });
}

/**
 * A narrow Jellyfin adapter for the packaged LG client. Owner activity uses
 * Jellyfin. Extra viewers share catalog access only and use local activity.
 * Unknown endpoints stay closed for extra viewers, even after upstream updates.
 */
export class ViewerLibrary {
  private readonly options: Options;
  private readonly catalog = new Map<string, Facts>();

  constructor(options: Options) {
    this.options = options;
  }

  private read<T>(name: string, fallback: T): T {
    const { storage, scope } = this.options;
    const raw = storage.getItem(scope + ':' + name);
    return raw == null ? fallback : (JSON.parse(raw) as T);
  }

  private save(name: string, value: unknown) {
    const { storage, scope } = this.options;
    storage.setItem(scope + ':' + name, JSON.stringify(value));
  }

  private rows(): Rows {
    return new Map(
      this.read<Entry[]>('library', [])
        .filter((row) => safeId(row.id))
        .map((row) => [row.id, row])
    );
  }

  private saveRows(rows: Rows) {
    const records = [...rows.values()].filter(
      (r) => r.at || r.favorite || r.rating != null || r.likes != null
    );
    this.save('library', records);
  }

  private observe(item: Item) {
    if (!safeId(item.Id) || !item.Type || !KINDS.has(item.Type)) return;
    const facts: Facts = {
      ...this.catalog.get(item.Id),
      id: item.Id,
      kind: item.Type,
    };
    if (safeId(item.SeriesId)) facts.series = item.SeriesId;
    if (safeId(item.SeasonId)) facts.season = item.SeasonId;
    if (ticks(item.RunTimeTicks)) facts.duration = ticks(item.RunTimeTicks);
    this.catalog.delete(item.Id);
    this.catalog.set(item.Id, facts);
    if (this.catalog.size > 1024)
      this.catalog.delete(this.catalog.keys().next().value!);
  }

  // Nested episodes, box-set children and the current programme on a channel
  // may each carry their own copy of the signed-in user's watch data.
  private overlay<T>(value: T, rows = this.rows()): T {
    const played = new Map<string, number>();
    for (const row of rows.values()) {
      if (!row.plays || row.kind !== 'Episode') continue;
      for (const parent of [row.series, row.season])
        if (parent) played.set(parent, (played.get(parent) ?? 0) + 1);
    }
    const visit = (input: unknown): unknown => {
      if (Array.isArray(input)) return input.map(visit);
      if (!input || typeof input !== 'object') return input;
      const copy: Record<string, unknown> = {};
      for (const [key, child] of Object.entries(input)) {
        if (
          key === 'UserData' ||
          key === 'showWatchedAt' ||
          key === '__proto__'
        )
          continue;
        copy[key] = visit(child);
      }
      const item = input as Item;
      if ('UserData' in input || (item.Type && KINDS.has(item.Type))) {
        this.observe(item);
        const id = item.Id ?? '';
        const row = rows.get(id);
        const state = userData(id, row);
        if (item.Type === 'Series' || item.Type === 'Season') {
          const total =
            item.RecursiveItemCount ??
            (item.Type === 'Season' ? item.ChildCount : undefined);
          if (total) {
            const count = Math.min(total, played.get(id) ?? 0);
            state.Played = count === total;
            state.UnplayedItemCount = total - count;
            state.PlayedPercentage = (100 * count) / total;
          }
        }
        copy.UserData = state;
        if (row?.duration) copy.RunTimeTicks = row.duration;
      }
      return copy;
    };
    return visit(value) as T;
  }

  private async lookup(ids: string[], signal?: AbortSignal): Promise<Item[]> {
    const items: Item[] = [];
    for (let i = 0; i < ids.length; i += 32) {
      const batch = ids.slice(i, i + 32);
      const raw = (await this.options.send('GET', '/Items', {
        query: { userId: this.options.userId, Ids: batch.join(',') },
        signal,
      })) as Page;
      const byId = new Map((raw.Items ?? []).map((item) => [item.Id, item]));
      for (const id of batch) {
        const item = byId.get(id);
        if (item) items.push(item);
      }
    }
    return this.overlay(items);
  }

  // A player can report a stop after details have left the in-memory catalog.
  // Save the position immediately, then fill in missing identity on the next read.
  private async detailedRows(signal?: AbortSignal): Promise<Rows> {
    const rows = this.rows();
    const missing = [...rows.values()].filter((r) => !r.kind);
    if (!missing.length) return rows;
    await this.lookup(
      missing.map((r) => r.id),
      signal
    );
    const latest = this.rows();
    let changed = false;
    for (const { id } of missing) {
      const current = latest.get(id);
      const meta = this.catalog.get(id);
      if (!current || !meta || current.kind) continue;
      latest.set(id, { ...meta, ...current });
      changed = true;
    }
    if (changed) this.saveRows(latest);
    return latest;
  }

  private async saved(
    query: Query,
    filters: string[],
    signal?: AbortSignal
  ): Promise<Page> {
    const types = list(query.IncludeItemTypes);
    const ids = list(query.Ids);
    const time = (r: Entry) =>
      (filters.includes('isfavorite') ? r.favorite : r.at) ?? 0;
    const rows = types.length ? await this.detailedRows(signal) : this.rows();
    const records = [...rows.values()]
      .reverse()
      .filter(
        (row) =>
          (!types.length || (row.kind && types.includes(row.kind))) &&
          (!ids.length || ids.includes(row.id)) &&
          matches(row, filters)
      );
    const order = query.SortOrder === 'Ascending' ? 1 : -1;
    records.sort((a, b) => order * (time(a) - time(b)));
    const { start, end } = limited(query);
    const sort = list(query.SortBy)[0];
    const metadata = sort && sort !== 'DateCreated' && sort !== 'DatePlayed';
    const batch = metadata ? records : records.slice(start, end);
    const items = await this.lookup(
      batch.map((r) => r.id),
      signal
    );
    if (metadata) {
      items.sort((a, b) => {
        let cmp = 0;
        if (sort === 'CommunityRating')
          cmp = (a.CommunityRating ?? 0) - (b.CommunityRating ?? 0);
        if (sort === 'PremiereDate')
          cmp = (
            a.PremiereDate ?? String(a.ProductionYear ?? '')
          ).localeCompare(b.PremiereDate ?? String(b.ProductionYear ?? ''));
        return (cmp || (a.Name ?? '').localeCompare(b.Name ?? '')) * order;
      });
      return page(items, query);
    }
    return {
      Items: items,
      TotalRecordCount: records.length,
      StartIndex: start,
    };
  }

  // A server-side unplayed filter would hide the account owner's watched
  // titles. Read the unfiltered catalog and count matching local results.
  private async filtered(
    query: Query,
    filters: string[],
    signal?: AbortSignal
  ): Promise<Page> {
    const rows = this.rows();
    if (
      !filters.includes('isunplayed') &&
      ![...rows.values()].some((r) => matches(r, filters))
    )
      return page([], query);
    const { end } = limited(query);
    const matchesHere: Item[] = [];
    let cursor = 0;
    for (;;) {
      const result = (await this.options.send('GET', '/Items', {
        signal,
        query: {
          ...query,
          Filters: undefined,
          IsPlayed: undefined,
          IsFavorite: undefined,
          StartIndex: cursor,
          Limit: 80,
        },
      })) as Page;
      const batch = result.Items ?? [];
      for (const item of this.overlay(batch, rows)) {
        if (item.Id && matches(rows.get(item.Id) ?? { id: item.Id }, filters))
          matchesHere.push(item);
      }
      cursor += batch.length;
      if (
        !batch.length ||
        cursor >= (result.TotalRecordCount ?? 0) ||
        matchesHere.length > end
      )
        return page(matchesHere, query);
    }
  }

  private async episodes(
    series: string,
    init: Init,
    start?: string
  ): Promise<Item[]> {
    if (!safeId(series)) return [];
    const result = (await this.options.send(
      'GET',
      '/Shows/' + series + '/Episodes',
      {
        query: {
          userId: this.options.userId,
          StartItemId: start,
          Limit: start ? 100 : 2000,
        },
        signal: init.signal,
      }
    )) as Page;
    return this.overlay(result.Items ?? []);
  }

  private async nextUp(init: Init): Promise<Page> {
    const query = init.query ?? {};
    const requested = query.SeriesId ?? query.ParentId;
    const rows = await this.detailedRows(init.signal);
    const recent = [...rows.values()]
      .reverse()
      .filter((row) => row.series && row.at && row.kind === 'Episode')
      .sort((a, b) => b.at! - a.at!);
    const shows = safeId(requested)
      ? [requested]
      : [...new Set(recent.map((r) => r.series!))].slice(0, 24);

    const pick = async (series: string): Promise<Item | undefined> => {
      const current = recent.find((e) => e.series === series);
      if (current && isPlaying(current)) {
        if (query.EnableResumable != null && !enabled(query.EnableResumable))
          return;
        return (await this.lookup([current.id], init.signal))[0];
      }
      const episodes = await this.episodes(series, init, current?.id);
      const at = current ? episodes.findIndex((e) => e.Id === current.id) : -1;
      if (current && at < 0) return;
      const next = episodes
        .slice(at + 1)
        .find((e) => live(e) && !e.UserData?.Played);
      if (next && current?.at) {
        const extension = next as Item & {
          aiostreams?: { showWatchedAt?: string };
        };
        extension.aiostreams = {
          ...extension.aiostreams,
          showWatchedAt: new Date(current.at).toISOString(),
        };
      }
      return next;
    };

    const items: Item[] = [];
    for (let offset = 0; offset < shows.length; offset += 3) {
      const batch = await Promise.all(
        shows.slice(offset, offset + 3).map(async (id) => {
          try {
            return await pick(id);
          } catch (error) {
            if (requested || init.signal?.aborted) throw error;
            return;
          }
        })
      );
      for (const item of batch) if (item) items.push(item);
    }
    return page(items, query);
  }

  private async history(query: Query, signal?: AbortSignal) {
    const start = Math.max(0, Number(query.cursor) || 0);
    const rows = this.rows();
    const records = [...rows.values()]
      .reverse()
      .filter((r) => r.at && r.kind !== 'Season')
      .sort((a, b) => b.at! - a.at!);
    const batch = records.slice(start, start + 50);
    const items = await this.lookup(
      batch.map((r) => r.id),
      signal
    );
    return {
      items: items.map((item): HistoryEntry => {
        const row = rows.get(item.Id!)!;
        return {
          userId: this.options.userId,
          itemKey: row.id,
          item,
          kind:
            item.Type === 'Episode'
              ? 'episode'
              : item.Type === 'Series'
                ? 'series'
                : 'movie',
          played: !!row.plays,
          playCount: row.plays ?? 0,
          positionMs: (row.position ?? 0) / TICKS_PER_MS,
          durationMs: (item.RunTimeTicks ?? 0) / TICKS_PER_MS,
          favorite: !!row.favorite,
          lastPlayedAt: row.at!,
          sortAt: row.at!,
          origin: 'local',
          tracker: null,
        };
      }),
      cursor:
        start + batch.length < records.length
          ? String(start + batch.length)
          : null,
    };
  }

  // Series and season edits are a single storage write, including when a user
  // chooses “Mark watched up to here” from the remote's episode menu.
  private async markGroup(
    id: string,
    through: boolean,
    played: boolean,
    init: Init
  ) {
    const meta = this.catalog.get(id) ?? this.rows().get(id);
    const series = meta?.kind === 'Series' ? id : meta?.series;
    if (!series) throw notAvailable();
    const episodes = await this.episodes(series, init);
    const target = episodes.findIndex((e) => e.Id === id);
    if (through && target < 0) throw notAvailable();
    const rows = this.rows();
    const now = Date.now();
    for (const [index, episode] of episodes.entries()) {
      if (through && index > target) break;
      if (meta?.kind === 'Season' && episode.SeasonId !== id) continue;
      if (!safeId(episode.Id) || !live(episode)) continue;
      this.observe(episode);
      const entry: Entry = {
        ...this.catalog.get(episode.Id),
        ...rows.get(episode.Id),
        id: episode.Id,
      };
      entry.plays = played ? 1 : 0;
      entry.at = played ? now : undefined;
      entry.position = 0;
      rows.delete(entry.id);
      rows.set(entry.id, entry);
    }
    this.saveRows(rows);
    return userData(id, { id, plays: played ? 1 : 0 });
  }

  private mutate(method: Method, path: string, init: Init) {
    const body = (init.body ?? {}) as Record<string, unknown>;
    const rows = this.rows();
    if (path === '/AIOStreams/History/Clear' && method === 'POST') {
      const keys = Array.isArray(body.itemKeys) ? body.itemKeys : null;
      let cleared = 0;
      for (const row of rows.values()) {
        if (!row.at || (keys && !keys.includes(row.id))) continue;
        recordPosition(row, 0, 0);
        cleared++;
      }
      this.saveRows(rows);
      return { cleared };
    }

    const through = /^\/AIOStreams\/PlayedUpTo\/([\w.:-]+)$/.exec(path);
    if (through && method === 'POST')
      return this.markGroup(through[1], true, true, init);
    const reporting = /^\/Sessions\/Playing(?:\/(?:Progress|Stopped))?$/.test(
      path
    );
    const [, action, target, field] =
      /^\/(UserPlayedItems|UserFavoriteItems|UserItems)\/([^/]+)(?:\/(UserData|Rating))?$/.exec(
        path
      ) ?? [];
    const id = reporting ? body.ItemId : target;
    if (!safeId(id)) throw notAvailable();
    const row: Entry = { ...this.catalog.get(id), ...rows.get(id), id };
    const now = Date.now();
    if (ticks(body.RunTimeTicks)) row.duration = ticks(body.RunTimeTicks);

    if (reporting && method === 'POST') {
      // Opening a version or failing to start cannot erase an existing resume point.
      const position = ticks(body.PositionTicks);
      if (!position || row.kind === 'TvChannel') return;
      recordPosition(row, position, now);
    } else if (action === 'UserFavoriteItems') {
      row.favorite = method === 'POST' ? now : undefined;
    } else if (action === 'UserPlayedItems') {
      if (row.kind === 'Season' || row.kind === 'Series')
        return this.markGroup(id, false, method === 'POST', init);
      row.plays = method === 'POST' ? 1 : 0;
      row.at = row.plays ? now : undefined;
      row.position = 0;
    } else if (field === 'Rating') {
      if (method === 'DELETE') {
        delete row.rating;
        delete row.likes;
      } else {
        row.likes = enabled(init.query?.Likes);
      }
    } else if (field === 'UserData' && method === 'POST') {
      if (typeof body.PlaybackPositionTicks === 'number') {
        recordPosition(row, ticks(body.PlaybackPositionTicks), now);
      }
      if (
        typeof body.Rating === 'number' &&
        body.Rating >= 0 &&
        body.Rating <= 10
      )
        row.rating = body.Rating;
      if (typeof body.IsFavorite === 'boolean')
        row.favorite = body.IsFavorite ? now : undefined;
    } else {
      throw notAvailable();
    }
    rows.delete(id);
    rows.set(id, row);
    this.saveRows(rows);
    return userData(id, row);
  }

  private async localGet(path: string, init: Init): Promise<unknown> {
    // Jellyfin treats query names case-insensitively. Normalize before deciding
    // whether to answer from this viewer's library, even for an older client.
    const query: Query = {};
    for (const [key, value] of Object.entries(init.query ?? {})) {
      const canonical = viewerFields.get(key.toLowerCase()) ?? key;
      query[canonical] = value;
    }
    init = { ...init, query };
    if (path === '/UserItems/Resume')
      return this.saved(query, ['isresumable'], init.signal);
    if (path === '/Shows/NextUp') return this.nextUp(init);
    if (path === '/AIOStreams/History') return this.history(query, init.signal);
    if (path === '/AIOStreams/Activity') return { users: [], sessions: [] };
    if (path === '/AIOStreams/Users' || path === '/Sessions') return [];
    if (path === '/QuickConnect/Enabled') return false;
    if (path === '/Shows/Upcoming' || path.startsWith('/Playlists/'))
      return page([], query);
    if (path === '/LiveTv/Channels') delete query.EnableFavoriteSorting;
    if (path === '/LiveTv/Channels' && enabled(query.IsFavorite))
      return this.saved(
        { ...query, IncludeItemTypes: 'TvChannel' },
        ['isfavorite'],
        init.signal
      );
    if (path === '/Items') {
      // The server builds its calendar and playlists from private activity.
      if (
        query.MinPremiereDate ||
        query.MaxPremiereDate ||
        list(query.IncludeItemTypes).some(
          (type) => type.toLowerCase() === 'playlist'
        )
      )
        return page([], query);
      const filters = list(query.Filters).map((f) => f.toLowerCase());
      if (enabled(query.IsFavorite)) filters.push('isfavorite');
      if (query.IsPlayed != null)
        filters.push(enabled(query.IsPlayed) ? 'isplayed' : 'isunplayed');
      if (filters.length) {
        if (
          !query.ParentId &&
          filters.some((f) =>
            ['isplayed', 'isfavorite', 'isresumable'].includes(f)
          )
        )
          return this.saved(query, filters, init.signal);
        return this.filtered(query, filters, init.signal);
      }
    }
    if (
      !/^\/(?:Items|UserViews|Genres|Search\/Hints|System\/Info\/Public|Items\/[\w.:-]+\/Similar|Shows\/[\w.:-]+\/(?:Seasons|Episodes)|MediaSegments\/[\w.:-]+|LiveTv\/(?:Channels|GuideInfo))$/.test(
        path
      )
    )
      throw notAvailable();
    return this.overlay(await this.options.send('GET', path, init));
  }

  async request(
    method: Method,
    path: string,
    init: Init = {}
  ): Promise<unknown> {
    const { send, userId, primary, defaults } = this.options;
    if (/[?#\\]|(?:^|\/)\.{1,2}(?:\/|$)/.test(path)) throw notAvailable();
    // Even the primary TV viewer gets device-local player and display settings.
    if (
      path === '/Users/Me' ||
      /^\/Users\/(?:[^/]+\/)?Configuration$/.test(path)
    ) {
      const config = {
        ...defaults,
        ...this.read<PlaybackPrefs>('playback', {}),
      };
      if (method === 'POST') {
        const data = (init.body ?? {}) as Record<string, unknown>;
        const edits = Object.fromEntries(
          Object.keys(defaults)
            .filter((key) => Object.prototype.hasOwnProperty.call(data, key))
            .map((key) => [key, data[key]])
        );
        this.save('playback', { ...config, ...edits });
        return;
      }
      return path === '/Users/Me'
        ? { Id: userId, Configuration: config }
        : config;
    }
    if (path.startsWith('/DisplayPreferences/')) {
      const key = 'display:' + path.slice('/DisplayPreferences/'.length);
      if (init.query?.userId && init.query.userId !== userId)
        return { CustomPrefs: {} };
      if (method === 'POST') {
        const data = init.body as
          { CustomPrefs?: Record<string, string> } | undefined;
        this.save(key, data?.CustomPrefs ?? {});
        return;
      }
      return { CustomPrefs: this.read(key, {}) };
    }

    // These POSTs read the catalog's available files, tracks or schedules.
    if (
      method === 'POST' &&
      (path === '/LiveTv/Programs' ||
        /^\/Items\/[\w.:-]+\/(?:PlaybackInfo|ChooseFile)$/.test(path))
    ) {
      const result = await send(method, path, init);
      return primary ? result : this.overlay(result);
    }
    if (primary) {
      if (
        method === 'GET' ||
        /^\/(?:UserFavoriteItems|UserPlayedItems|UserItems|Sessions\/Playing|AIOStreams\/PlayedUpTo|QuickConnect\/Authorize|Videos\/ActiveEncodings|LiveStreams\/Close)(?:\/|$)/.test(
          path
        )
      )
        return send(method, path, init);
      throw notAvailable();
    }
    return method === 'GET'
      ? this.localGet(path, init)
      : this.mutate(method, path, init);
  }
}
