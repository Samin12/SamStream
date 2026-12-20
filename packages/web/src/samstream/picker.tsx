// SPDX-License-Identifier: AGPL-3.0-only
import React from 'react';
import { t } from '@lingui/core/macro';
import { Trans } from '@lingui/react/macro';
import { currentHost } from '@/lib/hosts';
import { useAction } from '@/lib/input';
import { Brand, useStart } from './common';
import {
  MAX_VIEWERS,
  OWNER,
  removeViewer,
  saveViewer,
  viewersFor,
  type Viewer,
} from './profiles';

import { colors, Face } from './face';

export function Picker({
  account,
  onChoose,
}: {
  account: string;
  onChoose: (viewer: Viewer) => void;
}) {
  const [list, setList] = React.useState(() => viewersFor(account));
  const [managing, manage] = React.useState(false);
  const [editing, edit] = React.useState<Viewer | null>(null);
  const name = editing?.name || '';
  const [confirm, ask] = React.useState(false);
  const [error, warn] = React.useState('');
  const [selected, select] = React.useState(list[0].id);
  const stage = confirm
    ? 'remove'
    : editing
      ? 'edit'
      : managing
        ? 'manage'
        : 'choose';
  useStart(stage);
  function back() {
    warn('');
    if (confirm) ask(false);
    else if (editing) edit(null);
    else if (managing) manage(false);
    else currentHost().exit?.();
  }
  useAction('back', back);
  function update(remove: boolean) {
    if (!editing) return;
    try {
      const next = remove
        ? removeViewer(account, editing.id)
        : saveViewer(account, editing);
      setList(next);
      const current =
        next.find((v) => v.id === editing.id) || next[next.length - 1];
      select(current.id);
      ask(false);
      edit(null);
      warn('');
      if (!editing.id) onChoose(current);
    } catch (e) {
      warn(e instanceof Error ? e.message : t`Please try again.`);
    }
  }

  return (
    <main className="lg-stage lg-profiles" data-lg-screen={stage}>
      <Brand />
      <section>
        {editing ? (
          confirm ? (
            <>
              <h1>
                <Trans>Remove {name}?</Trans>
              </h1>
              <p>
                <Trans>
                  This removes this viewer’s favorites, progress and settings
                  from this TV.
                </Trans>
              </p>
              <div className="lg-controls">
                <button data-nav-start className="lg-primary" onClick={back}>
                  <Trans>Keep profile</Trans>
                </button>
                <button className="lg-danger" onClick={() => update(true)}>
                  <Trans>Remove profile</Trans>
                </button>
              </div>
            </>
          ) : (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                update(false);
              }}
            >
              <h1>{editing.id ? t`Edit profile` : t`Add profile`}</h1>
              <p>
                {editing.id === OWNER
                  ? t`This profile uses your server favorites and watch history.`
                  : t`Favorites, versions and progress stay on this TV.`}
              </p>
              <div className="lg-faces" data-nav-row>
                {colors.map(([name], face) => (
                  <button
                    key={name}
                    type="button"
                    aria-label={name}
                    aria-pressed={face === editing.face}
                    onClick={() => edit({ ...editing, face })}
                  >
                    <Face number={face} />
                  </button>
                ))}
              </div>
              <input
                aria-label={t`Profile name`}
                autoComplete="off"
                value={editing.name}
                maxLength={20}
                data-nav-start
                placeholder={t`Profile name`}
                onChange={(e) => {
                  edit({ ...editing, name: e.target.value });
                  warn('');
                }}
              />
              <div className="lg-controls">
                <button className="lg-primary" type="submit">
                  {editing.id ? t`Save profile` : t`Create profile`}
                </button>
                <button type="button" onClick={back}>
                  <Trans>Cancel</Trans>
                </button>
                {editing.id && editing.id !== OWNER && (
                  <button
                    type="button"
                    className="lg-danger"
                    onClick={() => ask(true)}
                  >
                    <Trans>Remove profile</Trans>
                  </button>
                )}
              </div>
            </form>
          )
        ) : (
          <>
            <h1>{managing ? t`Manage profiles` : t`Who’s watching?`}</h1>
            <div className="lg-viewers" data-nav-row>
              {list.map((v) => (
                <button
                  key={v.id}
                  data-nav-start={v.id === selected || undefined}
                  onClick={() => {
                    select(v.id);
                    if (managing) edit(v);
                    else onChoose(v);
                  }}
                >
                  <Face number={v.face} />
                  <span>{v.name}</span>
                  <small>
                    {v.id === OWNER ? t`Server profile` : t`On this TV`}
                  </small>
                </button>
              ))}
              {list.length < MAX_VIEWERS && (
                <button
                  aria-label={t`Add profile`}
                  onClick={() =>
                    edit({
                      id: '',
                      name: '',
                      face: colors.findIndex((_, i) =>
                        list.every((v) => v.face !== i)
                      ),
                    })
                  }
                >
                  <div className="lg-face lg-plus">+</div>
                  <span>
                    <Trans>Add profile</Trans>
                  </span>
                </button>
              )}
            </div>
            <div className="lg-controls">
              <button onClick={() => manage(!managing)}>
                {managing ? t`Done` : t`Manage profiles`}
              </button>
            </div>
            <p className="lg-fine">
              <Trans>Anyone using this TV can switch profiles.</Trans>
            </p>
          </>
        )}
        {error && (
          <div className="lg-warning" role="alert">
            {error}
          </div>
        )}
      </section>
    </main>
  );
}
