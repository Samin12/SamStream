// SPDX-License-Identifier: AGPL-3.0-only
import { JellyfinClient, JellyfinError } from '@/lib/jellyfin/client';
import {
  clearCredentials,
  readCredentials,
  saveCredentials,
} from '@/lib/jellyfin/credentials';
import type {
  AuthenticationResult,
  QuickConnectResult,
  UserDto,
} from '@/lib/jellyfin/types';

export const DEFAULT_SERVER =
  'https://aiostreamsfortheweebsstable.midnightignite.me/jellyfin';
const ADDRESS_KEY = 'samstream.lg.server';
export type Login = { client: JellyfinClient; user: UserDto };

export function address(input: string): string {
  const raw = input.trim();
  const parsed = new URL(raw.includes('://') ? raw : 'https://' + raw);
  if (
    !raw ||
    parsed.protocol !== 'https:' ||
    parsed.username ||
    parsed.password ||
    parsed.search ||
    parsed.hash ||
    /[\\\s]/.test(raw)
  )
    throw new Error('Enter an HTTPS server address without account details.');
  const path = parsed.pathname
    .replace(/\/+$/, '')
    .replace(/\/web(?:\/index\.html)?$/i, '');
  return parsed.origin + (path || '/jellyfin');
}

export function lastServer(): string {
  try {
    return address(localStorage.getItem(ADDRESS_KEY) || DEFAULT_SERVER);
  } catch {
    return DEFAULT_SERVER;
  }
}

function cancelled() {
  return new DOMException('', 'AbortError');
}

async function request<T>(
  client: JellyfinClient,
  method: 'GET' | 'POST',
  path: string,
  outer: AbortSignal,
  options: { query?: Record<string, string>; body?: unknown } = {}
): Promise<T> {
  if (outer.aborted) throw cancelled();
  const inner = new AbortController();
  const abort = () => inner.abort();
  outer.addEventListener('abort', abort, { once: true });
  const timer = setTimeout(abort, 15_000);
  try {
    const result = await client.request<T>(method, path, {
      ...options,
      signal: inner.signal,
    });
    if (outer.aborted) throw cancelled();
    return result;
  } finally {
    clearTimeout(timer);
    outer.removeEventListener('abort', abort);
  }
}

export async function restore(
  base: string,
  signal: AbortSignal
): Promise<Login | null> {
  const stored = readCredentials(base);
  if (!stored) return null;
  const client = new JellyfinClient(base, stored.token);
  try {
    const user = await request<UserDto>(client, 'GET', '/Users/Me', signal);
    if (!user?.Id || user.Id !== stored.userId) return null;
    return { client, user };
  } catch (e) {
    if (e instanceof JellyfinError && e.status === 401) {
      clearCredentials(base);
      return null;
    }
    throw e;
  }
}

function waitForApproval(signal: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    const cancel = () => {
      clearTimeout(timer);
      reject(cancelled());
    };
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', cancel);
      resolve();
    }, 2500);
    if (signal.aborted) cancel();
    else signal.addEventListener('abort', cancel, { once: true });
  });
}

/** A code is deliberately short lived. The poll secret stays in this closure. */
export async function pair(
  base: string,
  signal: AbortSignal,
  showCode: (code: string) => void
): Promise<Login> {
  const client = new JellyfinClient(base);
  const result = await request<QuickConnectResult>(
    client,
    'POST',
    '/QuickConnect/Initiate',
    signal
  );
  const secret = result?.Secret;
  if (!secret || !/^\d{6}$/.test(result?.Code || ''))
    throw new Error('No code');
  showCode(result.Code!);
  const expires = Date.now() + 10 * 60_000;
  let failures = 0;
  while (Date.now() < expires) {
    await waitForApproval(signal);
    try {
      const status = await request<QuickConnectResult>(
        client,
        'GET',
        '/QuickConnect/Connect',
        signal,
        { query: { secret } }
      );
      failures = 0;
      if (!status?.Authenticated) continue;
    } catch (e) {
      if (
        signal.aborted ||
        (e instanceof JellyfinError && e.status < 500 && e.status !== 429) ||
        ++failures >= 3
      )
        throw e;
      continue;
    }
    const login = await request<AuthenticationResult>(
      client,
      'POST',
      '/Users/AuthenticateWithQuickConnect',
      signal,
      {
        body: { Secret: secret },
      }
    );
    if (!login?.User?.Id || !login.AccessToken || signal.aborted)
      throw new Error('Sign-in failed');
    localStorage.setItem(ADDRESS_KEY, base);
    saveCredentials(base, {
      token: login.AccessToken,
      serverId: login.ServerId || '',
      userId: login.User.Id,
    });
    if (readCredentials(base)?.token !== login.AccessToken)
      throw new Error('Could not save this sign-in');
    return { client: client.withToken(login.AccessToken), user: login.User };
  }
  throw new Error('Code expired');
}
