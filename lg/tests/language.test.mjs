// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  audioFacts,
  audioMetadata,
  automaticVersion,
  compareVersions,
  dialoguePool,
  languageRank,
  respectManualPicks,
  trackLanguage,
  tracksChanged,
} from '../../packages/web/src/samstream/language.ts';

import {
  captionAddress,
  captionText,
  serverCaption,
} from '../../packages/web/src/samstream/caption.ts';
import { parseSubtitle } from '../../packages/web/src/lib/subtitles/cues.ts';

const defaults = {
  AudioLanguages: ['eng'],
  PlayDefaultAudioTrack: false,
  SubtitleLanguages: ['eng'],
  SubtitleMode: 'Always',
};
const same = (a, b) => a === b;
const audio = (Language, Title) => ({ Type: 'Audio', Language, Title });
const sub = (Language, Title) => ({ Type: 'Subtitle', Language, Title });
function version(Id, MediaStreams = [], languages = [], prefs = defaults) {
  const source = { Id, MediaStreams, aiostreams: { languages } };
  return { ...source, samstreamRank: languageRank(source, prefs, same) };
}

test('normalizes ISO and translated track labels without overriding a known language', () => {
  for (const tag of [
    'en',
    'ENG',
    'en_US',
    'en-GB',
    'English',
    'Anglais',
    '영어',
  ]) {
    assert.equal(trackLanguage(tag), 'eng', tag);
  }
  assert.equal(trackLanguage('und', 'Track 3 [English]'), 'eng');
  assert.equal(trackLanguage('', 'ENG · SDH'), 'eng');
  assert.equal(trackLanguage('fra', 'English commentary'), 'fra');
  assert.equal(trackLanguage(undefined, 'Engine noise'), undefined);
  assert.equal(trackLanguage('Multi'), undefined);
});

test('only matching probed or native stream lists can fill missing TV tags', () => {
  const rows = [audio('fra'), audio('eng')];
  const source = {
    MediaStreams: rows,
    aiostreams: { languages: ['English', 'French'] },
  };
  assert.deepEqual(audioMetadata(source, 2), []);
  source.aiostreams.mediaInfoQuality = 'probe';
  assert.deepEqual(audioMetadata(source, 1), []);
  const tv = { label: '', language: 'und' };
  assert.equal(audioFacts(tv, audioMetadata(source, 2)[1]).lang, 'eng');
  assert.equal(audioFacts({ ...tv, language: 'fra' }, rows[1]).lang, 'fra');
});

test('the English dialogue pool excludes commentary and marks audio description separately', () => {
  const tracks = [
    audioFacts({ label: 'Default', language: 'fra' }),
    audioFacts({ label: 'Director', language: 'en', kind: 'commentary' }),
    audioFacts({ label: 'AD', language: 'en' }),
    audioFacts({ label: 'Main', language: 'eng' }),
  ];
  const pool = dialoguePool(tracks, ['eng'], same);
  assert.deepEqual(pool, [tracks[2], tracks[3]]);
  assert.equal(
    pool.find((t) => !t.visualImpaired),
    tracks[3]
  );
  assert.deepEqual(dialoguePool(tracks, ['fra'], same), [tracks[0]]);
});

test('full English captions beat signs and forced tracks, including on resume or autoplay', () => {
  const forced = version('forced', [
    audio('eng'),
    { ...sub('eng'), IsForced: true },
  ]);
  const signs = version('signs', [audio('en-CA'), sub('eng', 'Signs & Songs')]);
  const caps = version('full', [audio('fra'), audio('eng'), sub('eng', 'SDH')]);
  const hinted = version('hinted', [sub('eng')], ['English']);
  const other = version('other', [audio('fra'), sub('eng')], ['English']);
  const unknown = version('unknown');
  const list = [forced, other, unknown, signs, hinted, caps].sort(
    compareVersions
  );
  assert.deepEqual(
    list.map((s) => s.Id),
    ['full', 'hinted', 'forced', 'signs', 'unknown', 'other']
  );
  assert.equal(automaticVersion(list, forced), caps);
  assert.equal(automaticVersion(list, other), caps);
});

test('valid saved versions break ties, unavailable versions never play', () => {
  const a = version('first', [audio('eng'), sub('en')]);
  const b = version('second', [audio('en'), sub('English')]);
  assert.equal(automaticVersion([a, b], b), b);
  assert.equal(automaticVersion([a], b), a);
  assert.equal(automaticVersion([]), undefined);
});

test('an all-foreign list waits for explicit selection, and unknown metadata remains playable', () => {
  const wrong = version('wrong', [audio('fra'), sub('eng')]);
  assert.equal(automaticVersion([wrong]), undefined);
  assert.equal(
    automaticVersion([
      version('commentary', [audio('eng', 'Director commentary')], ['English']),
    ]),
    undefined
  );
  assert.equal(
    automaticVersion([version('parsed', [], ['French'])]),
    undefined
  );
  assert.equal(
    automaticVersion([version('unlabelled', [], ['Multi'])]).Id,
    'unlabelled'
  );
});

test('changing viewer preferences changes the ranking and subtitles can be turned off', () => {
  const prefs = { ...defaults, AudioLanguages: ['fra'], SubtitleMode: 'None' };
  const french = version('fr', [audio('fra')], [], prefs);
  const english = version('en', [audio('eng'), sub('eng')], [], prefs);
  const withSub = version('fr-sub', [audio('fra'), sub('eng')], [], prefs);
  assert.equal(
    automaticVersion([english, french].sort(compareVersions)),
    french
  );
  assert.equal(compareVersions(french, withSub), 0);
});

test('late MKV and server tracks update automatic picks without resetting either manual control', () => {
  const first = [{ type: 'audio', id: '0', lang: 'fra' }];
  const late = [
    ...first,
    { type: 'audio', id: '1', lang: 'eng' },
    { type: 'subtitle', id: 'mkv:3', lang: 'eng' },
  ];
  assert.equal(tracksChanged(first, late), true);
  assert.equal(tracksChanged(late, structuredClone(late)), false);
  assert.equal(tracksChanged(first, [{ ...first[0], lang: 'eng' }]), true);
  const auto = { audio: '1', subtitle: 'mkv:3' };
  assert.deepEqual(respectManualPicks(auto, {}, late, []), auto);
  assert.deepEqual(respectManualPicks(auto, { audio: '0' }, late, []), {
    ...auto,
    audio: '0',
  });
  assert.deepEqual(respectManualPicks(auto, { subtitle: null }, late, []), {
    ...auto,
    subtitle: null,
  });
  const both = { audio: '0', subtitle: 'server:5' };
  assert.deepEqual(
    respectManualPicks(auto, both, late, [{ id: 'server:5' }]),
    both
  );
  assert.deepEqual(respectManualPicks(auto, both, late, []), {
    ...auto,
    audio: '0',
  });
});

const endpoint = 'https://library.invalid/jellyfin';
const caption = endpoint + '/Videos/demo/Subtitles/0/Stream.vtt';

test('resolve relative and absolute captions on the mounted server without crossing origins', () => {
  for (const path of [
    caption,
    '/Videos/demo/Subtitles/0/Stream.vtt',
    'Videos/demo/Subtitles/0/Stream.vtt',
    '/jellyfin/Videos/demo/Subtitles/0/Stream.vtt',
  ]) {
    assert.equal(captionAddress(path + '?p=1', endpoint), caption + '?p=1');
  }
  for (const path of [
    'https://elsewhere.invalid/track.vtt',
    '//other.invalid',
    'file:///track',
    'http://library.invalid/test',
    'https://a@library.invalid/track',
    '',
  ]) {
    assert.equal(captionAddress(path, endpoint), null);
  }
});

test('the sidecar reader uses HTTPS on the connected server only', async () => {
  assert.ok(serverCaption(caption, endpoint));
  assert.ok(!serverCaption(caption.replace('https:', 'http:'), endpoint));
  assert.ok(!serverCaption('https://other.invalid/Stream.vtt', endpoint));
  assert.ok(
    !serverCaption('https://example@other.invalid/Stream.vtt', endpoint)
  );
  assert.ok(!serverCaption('file:///Stream.vtt', endpoint));
  assert.ok(!serverCaption('not a URL', endpoint));
  let sent = false;
  await assert.rejects(
    captionText(
      'http://example.invalid/',
      () => {
        sent = true;
      },
      new AbortController().signal
    )
  );
  assert.equal(sent, false);
});

test('selected server captions use one bounded request with no user credentials and preserve timed text', async () => {
  for (const file of [
    'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nIt’s ready.\n',
    '1\n00:00:01,000 --> 00:00:02,000\nIt’s ready.\n',
  ]) {
    const bytes = new TextEncoder().encode(file);
    let count = 0;
    const request = async (url, init) => {
      count++;
      assert.equal(url, caption);
      assert.deepEqual(init, { headers: { Range: 'bytes=0-4194304' } });
      const body = new ReadableStream({
        start(controller) {
          for (const byte of bytes) controller.enqueue(Uint8Array.of(byte));
          controller.close();
        },
      });
      return new Response(body, {
        status: 206,
        headers: {
          'content-range': `bytes 0-${bytes.length - 1}/${bytes.length}`,
        },
      });
    };
    const text = await captionText(
      caption,
      request,
      new AbortController().signal
    );
    assert.equal(count, 1);
    assert.deepEqual(parseSubtitle(text), [
      { startMs: 1000, endMs: 2000, text: 'It’s ready.' },
    ]);
  }
});

test('oversized and incomplete sidecars are rejected even when Range is ignored', async () => {
  const from = (response) =>
    captionText(caption, async () => response, new AbortController().signal);
  await assert.rejects(
    from(
      new Response('x', {
        status: 206,
        headers: { 'content-range': 'bytes 0-0/999' },
      })
    )
  );
  await assert.rejects(
    from(
      new Response('x', {
        status: 206,
        headers: { 'content-range': 'bytes 0-8/9' },
      })
    )
  );
  await assert.rejects(from(new Response(new Uint8Array(4194305))));
  await assert.rejects(from(new Response('', { status: 404 })));
});

test('turning captions off cancels an unfinished sidecar instead of showing stale cues', async () => {
  const pending = new AbortController();
  let cancelled = false;
  const body = new ReadableStream({
    cancel() {
      cancelled = true;
    },
  });
  const next = captionText(
    caption,
    async () => new Response(body),
    pending.signal
  );
  await Promise.resolve();
  pending.abort();
  await assert.rejects(next);
  assert.ok(cancelled);
});
