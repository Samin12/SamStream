// SPDX-License-Identifier: AGPL-3.0-only
import React from 'react';
import { t } from '@lingui/core/macro';
import { Trans } from '@lingui/react/macro';
import { currentHost } from '@/lib/hosts';
import { useAction } from '@/lib/input';
import { parseCues } from '@/lib/subtitles/cues';
import { useStart } from './common';

const cues = parseCues(__SAMSTREAM_SAMPLE_VTT__);

/** A real file served by the TV package. No sign-in or playback reporting. */
export function Sample({ close }: { close: () => void }) {
  const [format, setFormat] = React.useState<'MKV' | 'MP4'>('MKV');
  const [state, set] = React.useState<
    'playing' | 'paused' | 'error' | 'finished' | 'starting'
  >('starting');
  const [caption, show] = React.useState('');
  const video = React.useRef<HTMLVideoElement>(null);
  const other = format === 'MKV' ? 'MP4' : 'MKV';
  const error = state === 'error';
  const running = state === 'playing';
  useStart(format + String(error));
  useAction('back', close);
  React.useEffect(() => {
    currentHost().keepAwake?.(running);
    return () => currentHost().keepAwake?.(false);
  }, [running]);
  function toggle() {
    const media = video.current;
    if (!media) return;
    if (media.paused) void media.play().catch(() => set('error'));
    else media.pause();
  }
  return (
    <main className="lg-stage lg-sample" data-lg-screen="sample">
      <video
        key={format}
        ref={video}
        autoPlay
        playsInline
        src={
          format === 'MKV'
            ? './sample/demo-moon-mkv.mkv'
            : './sample/demo-moon-hd.mp4'
        }
        onPlaying={() => set('playing')}
        onEnded={() => set('finished')}
        onPause={() => set((s) => (s === 'playing' ? 'paused' : s))}
        onError={() => {
          set('error');
          show('');
        }}
        onLoadedMetadata={(e) => {
          const tracks = e.currentTarget.textTracks;
          for (let i = 0; i < tracks.length; i++) tracks[i].mode = 'disabled';
        }}
        onTimeUpdate={(e) => {
          const ms = e.currentTarget.currentTime * 1000;
          show(
            cues.find((cue) => cue.startMs <= ms && ms < cue.endMs)?.text || ''
          );
        }}
      />
      <section>
        <h2>
          <Trans>
            Earthbound <small>{format} · 720p · English captions</small>
          </Trans>
        </h2>
        <div className="lg-controls">
          {!error && (
            <button data-nav-start onClick={toggle}>
              {running ? t`Pause` : state === 'finished' ? t`Replay` : t`Play`}
            </button>
          )}
          <button
            data-nav-start={error || undefined}
            onClick={() => {
              show('');
              set('starting');
              setFormat(other);
            }}
          >
            <Trans>Try {other}</Trans>
          </button>
          <button onClick={close}>
            <Trans>Done</Trans>
          </button>
        </div>
      </section>
      {error && (
        <p role="alert">
          <Trans>
            This TV couldn’t play the {format} sample. Try {other}.
          </Trans>
        </p>
      )}
      {caption && <div className="lg-caption">{caption}</div>}
    </main>
  );
}
