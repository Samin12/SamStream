// SPDX-License-Identifier: AGPL-3.0-only
import React from 'react';
import { t } from '@lingui/core/macro';
import { Trans } from '@lingui/react/macro';
import { RouterProvider } from '@tanstack/react-router';
import { webRouter } from '@/router';
import { SessionProvider } from '@/lib/jellyfin/session';
import { watchServer } from '@/lib/jellyfin/connection';
import { clearCredentials, readCredentials } from '@/lib/jellyfin/credentials';
import {
  useServerInfoQuery,
  ServerInfoProvider,
  NO_SERVER_INFO,
} from '@/lib/jellyfin/server-info';
import { SplashEnd } from '@/lib/splash';
import { useAction } from '@/lib/input';
import { currentHost } from '@/lib/hosts';
import {
  address,
  DEFAULT_SERVER,
  lastServer,
  pair,
  restore,
  type Login,
} from './connection';
import {
  accountKey,
  viewersFor,
  viewerScope,
  OWNER,
  type Viewer,
} from './profiles';
import { activateViewer } from './scope';
import { ViewerClient, DEFAULT_PLAYBACK } from './viewer-client';
import { Picker } from './picker';
import { Sample } from './sample';
import { Brand, useStart } from './common';
import './lg.css';

const PICK = 'samstream.pick';

type Screen =
  | { kind: 'check' | 'welcome' | 'edit' | 'sample' | 'starting' }
  | { kind: 'pair'; code: string }
  | { kind: 'error'; message: string; reconnect: boolean }
  | { kind: 'choose'; login: Login; account: string }
  | { kind: 'library'; login: Login; viewer: Viewer; client: ViewerClient };

// Restart on Home with a new query client and player state. A late progress
// event is still bound to its original client until this page has gone away.
function restart(pick: boolean) {
  try {
    if (pick) sessionStorage.setItem(PICK, '1');
    else sessionStorage.removeItem(PICK);
  } catch {
    /* The next launch will still ask when several viewers exist. */
  }
  if (location.hash) location.hash = '/';
  location.reload();
}

function Library({
  login,
  viewer,
  client,
}: Extract<Screen, { kind: 'library' }>) {
  const info = useServerInfoQuery(client);
  React.useEffect(() => watchServer(client.base), [client]);
  const branding = React.useMemo(() => {
    const server = info.data ?? NO_SERVER_INFO;
    const features = {
      ...server.features,
      users: 0,
      parties: 0,
      reports: 0,
      history: 0,
    };
    if (!client.primary) features.playedUpTo = 0;
    return {
      ...server,
      features,
      logo: null,
      name: t`SamStream`,
      css: null,
      community: null,
      reports: null,
      parties: null,
      configureUrl: null,
    };
  }, [client, info.data]);
  const user = React.useMemo(
    () => ({
      Id: login.user.Id,
      Name: viewer.name,
      Configuration: DEFAULT_PLAYBACK,
    }),
    [login, viewer]
  );
  const signOut = React.useCallback(() => {
    if (!client.primary) return;
    clearCredentials(client.base);
    void login.client
      .request('POST', '/Sessions/Logout', { keepalive: true })
      .catch(() => {});
    restart(false);
  }, [client, login]);
  return (
    <ServerInfoProvider value={branding}>
      <SessionProvider
        client={client}
        user={user}
        switchUser={() => restart(true)}
        signOut={signOut}
      >
        <RouterProvider router={webRouter} />
      </SessionProvider>
    </ServerInfoProvider>
  );
}

export default function LGApp() {
  const [base, setBase] = React.useState(lastServer);
  const [draft, setDraft] = React.useState(base);
  const [validation, setValidation] = React.useState('');
  const [screen, set] = React.useState<Screen>({ kind: 'check' });
  const pending = React.useRef<AbortController | null>(null);
  const begin = () => {
    pending.current?.abort();
    pending.current = new AbortController();
    return pending.current.signal;
  };
  const open = React.useCallback(
    (login: Login, account: string, viewer: Viewer) => {
      const scope = viewerScope(account, viewer);
      const client = new ViewerClient(
        login.client,
        login.user.Id!,
        scope,
        viewer.id === OWNER
      );
      activateViewer(scope, client.primary, viewer.face);
      set({ kind: 'library', login, viewer, client });
    },
    []
  );
  const connected = React.useCallback(
    (login: Login, fresh: boolean) => {
      const account = accountKey(login.client.base, login.user.Id!);
      const list = viewersFor(account);
      let choose = fresh || list.length > 1;
      try {
        choose ||= !!sessionStorage.getItem(PICK);
        sessionStorage.removeItem(PICK);
      } catch {
        /* Optional one-use flag. */
      }
      if (choose) set({ kind: 'choose', login, account });
      else open(login, account, list[0]);
    },
    [open]
  );

  const connect = React.useCallback(
    (server: string, initial: boolean) => {
      const signal = begin();
      set({ kind: initial ? 'check' : 'starting' });
      const saved = readCredentials(server);
      async function run() {
        if (saved) {
          const login = await restore(server, signal);
          if (signal.aborted) return;
          if (login) return connected(login, false);
        }
        if (initial) return set({ kind: 'welcome' });
        const login = await pair(server, signal, (code) =>
          set({ kind: 'pair', code })
        );
        if (!signal.aborted) connected(login, true);
      }
      void run().catch(() => {
        if (signal.aborted) return;
        const reconnect = !!readCredentials(server);
        set({
          kind: 'error',
          reconnect,
          message: reconnect
            ? t`Your sign-in is saved. Check the network and try again.`
            : t`Check the server address or request a fresh code. Keep this screen open until you approve it.`,
        });
      });
    },
    [connected]
  );

  React.useEffect(() => {
    connect(lastServer(), true);
    return () => pending.current?.abort();
  }, [connect]);
  const back = () => {
    pending.current?.abort();
    set({ kind: 'welcome' });
  };
  useAction(
    'back',
    () => {
      if (screen.kind === 'welcome') currentHost().exit?.();
      else back();
    },
    !['library', 'choose', 'sample'].includes(screen.kind)
  );
  useStart(screen.kind, !['library', 'choose', 'sample'].includes(screen.kind));

  const edit = () => {
    setDraft(base);
    setValidation('');
    set({ kind: 'edit' });
  };
  const save = (e: React.FormEvent) => {
    e.preventDefault();
    try {
      setBase(address(draft));
      set({ kind: 'welcome' });
    } catch {
      setValidation(
        t`Enter a valid HTTPS server address without a token or username.`
      );
    }
  };

  if (screen.kind === 'library')
    return (
      <>
        <SplashEnd />
        <Library {...screen} />
      </>
    );
  if (screen.kind === 'choose')
    return (
      <>
        <SplashEnd />
        <Picker
          account={screen.account}
          onChoose={(viewer) => open(screen.login, screen.account, viewer)}
        />
      </>
    );
  if (screen.kind === 'sample') return <Sample close={back} />;
  return (
    <main className="lg-stage lg-welcome" data-lg-screen={screen.kind}>
      <SplashEnd />
      <Brand />
      <section className="lg-intro">
        {screen.kind === 'welcome' ? (
          <>
            <h1>
              <Trans>Watch on this TV</Trans>
            </h1>
            <p>
              <Trans>
                Use a phone or computer that’s already signed in to your server.
              </Trans>
            </p>
            <div className="lg-controls">
              <button
                className="lg-primary"
                data-nav-start
                onClick={() => connect(base, false)}
              >
                {readCredentials(base) ? t`Reconnect` : t`Quick Connect`}{' '}
                <span aria-hidden="true">→</span>
              </button>
              <button
                className="lg-subtle"
                onClick={() => set({ kind: 'sample' })}
              >
                <Trans>Try a sample</Trans>
              </button>
            </div>
            <button
              className="lg-server"
              onClick={edit}
              aria-label={t`Edit server`}
            >
              <span>
                {base === DEFAULT_SERVER
                  ? t`Midnight Ignite · AIOStreams Stable`
                  : new URL(base).host}
              </span>
              <span>
                <Trans>Edit server</Trans>
              </span>
            </button>
          </>
        ) : screen.kind === 'edit' ? (
          <form onSubmit={save}>
            <h1>
              <Trans>Server address</Trans>
            </h1>
            <p>
              <Trans>Enter the HTTPS address of your Jellyfin endpoint.</Trans>
            </p>
            <input
              type="text"
              inputMode="url"
              value={draft}
              autoComplete="off"
              autoCapitalize="off"
              spellCheck={false}
              aria-label={t`Server address`}
              onChange={(e) => setDraft(e.target.value)}
            />
            {validation && (
              <div className="lg-warning" role="alert">
                {validation}
              </div>
            )}
            <div className="lg-controls">
              <button data-nav-start type="submit" className="lg-primary">
                <Trans>Save</Trans>
              </button>
              <button
                type="button"
                onClick={() => {
                  setDraft(DEFAULT_SERVER);
                  setValidation('');
                }}
              >
                <Trans>Use default</Trans>
              </button>
              <button type="button" onClick={back}>
                <Trans>Cancel</Trans>
              </button>
            </div>
          </form>
        ) : screen.kind === 'pair' ? (
          <>
            <h1>
              <Trans>Quick Connect</Trans>
            </h1>
            <p>
              <Trans>
                On a signed-in device, open <strong>You → Quick Connect</strong>{' '}
                and approve this TV.
              </Trans>
            </p>
            <div
              className="lg-code"
              role="status"
              aria-label={screen.code.split('').join(' ')}
            >
              {screen.code.split('').map((digit, index) => (
                <b key={index} aria-hidden="true">
                  {digit}
                </b>
              ))}
            </div>
            <div className="lg-controls">
              <button data-nav-start onClick={back}>
                <Trans>Cancel</Trans>
              </button>
              <span className="lg-note">
                <Trans>Waiting for approval…</Trans>
              </span>
            </div>
          </>
        ) : screen.kind === 'error' ? (
          <>
            <h1>
              {screen.reconnect ? t`Server unavailable` : t`Couldn’t connect`}
            </h1>
            <p role="alert">{screen.message}</p>
            <div className="lg-controls">
              <button
                className="lg-primary"
                data-nav-start
                onClick={() => connect(base, false)}
              >
                <Trans>Try again</Trans>
              </button>
              <button onClick={edit}>
                <Trans>Edit server</Trans>
              </button>
              <button onClick={back}>
                <Trans>Back</Trans>
              </button>
            </div>
          </>
        ) : (
          <>
            <h1 role="status">
              <Trans>Connecting…</Trans>
            </h1>
            <p>{new URL(base).hostname}</p>
            <div className="lg-controls">
              <button data-nav-start onClick={back}>
                <Trans>Cancel</Trans>
              </button>
            </div>
          </>
        )}
      </section>
      <span className="lg-credit">
        <Trans>
          Earthbound <i /> NASA Scientific Visualization Studio
        </Trans>
      </span>
    </main>
  );
}
