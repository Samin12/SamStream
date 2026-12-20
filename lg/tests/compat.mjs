// SPDX-License-Identifier: AGPL-3.0-only
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { root } from '../verify.mjs';

// Chromium test builds without proprietary codecs can decode VP9/Opus.
// Only the fictional server supplies these files. Never change the IPK.
export const vp9 = process.env.SAMSTREAM_QA_VP9 === '1';

export function compatibleClips() {
  const staging = join(root, '.local/lg');
  mkdirSync(staging, { recursive: true });
  const dir = mkdtempSync(join(staging, 'test-media-'));
  const encode = (source, args, file) => {
    const path = join(dir, file);
    execFileSync(
      'ffmpeg',
      ['-v', 'error', '-nostdin', '-i', source, ...args, path],
      { timeout: 60000 }
    );
    return path;
  };
  const codec = [
    '-map_metadata',
    '-1',
    '-c:v',
    'libvpx-vp9',
    '-cpu-used',
    '7',
    '-deadline',
    'realtime',
    '-crf',
    '32',
    '-b:v',
    '0',
    '-c:a',
    'libopus',
    '-b:a',
    '48k',
  ];
  const mp4Flags = ['-strict', 'experimental', '-movflags', '+faststart'];
  const mkv = encode(
    join(root, 'apple/IntegrationTests/Fixtures/demo-languages.mkv'),
    [
      '-map',
      '0',
      ...codec,
      '-c:s',
      'srt',
      '-metadata:s:a:0',
      'language=fra',
      '-metadata:s:a:1',
      'language=eng',
      '-metadata:s:s:0',
      'language=fra',
      '-metadata:s:s:1',
      'language=eng',
      '-metadata:s:s:2',
      'language=eng',
      '-metadata:s:s:0',
      'title=French',
      '-metadata:s:s:1',
      'title=English forced',
      '-metadata:s:s:2',
      'title=English full',
    ],
    'languages.mkv'
  );
  const mp4 = encode(
    mkv,
    ['-map', '0', '-c', 'copy', '-c:s', 'mov_text', ...mp4Flags],
    'languages.mp4'
  );
  const short = encode(
    join(root, 'apple/DemoResources/demo-moon-hd.mp4'),
    ['-t', '8', '-map', '0:v', '-map', '0:a:0', ...codec, ...mp4Flags],
    'moon.mp4'
  );
  return {
    mkv: readFileSync(mkv),
    mp4: readFileSync(mp4),
    vtt: readFileSync(short),
  };
}
