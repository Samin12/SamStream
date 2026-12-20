// SPDX-License-Identifier: AGPL-3.0-only
import { createHash } from 'node:crypto';
import { readFileSync, realpathSync } from 'node:fs';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { basename, join } from 'node:path';
import { gunzipSync, gzipSync } from 'node:zlib';

export const root = join(import.meta.dirname, '..');
export const cli = realpathSync(
  join(root, 'packages/smart-tv/node_modules/@webos-tools/cli')
);
// Reuse the tar implementation bundled with our lockfile-pinned LG CLI.
const { Header } = createRequire(join(cli, 'package.json'))('tar');
export const appId = 'com.saminyasar.samstream';
export const serviceId = appId + '.service';
export const { version } = JSON.parse(
  readFileSync(join(root, 'lg/version.json'))
);
export const filename = `SamStream-${version}-webOS.ipk`;
export const digest = (bytes) =>
  createHash('sha256').update(bytes).digest('hex');

function check(ok, message) {
  if (!ok) throw new Error(message);
}

check(
  /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version),
  'Invalid webOS version'
);

// ares-package writes an ar archive containing two gzip-compressed tar files.
// Its tar entries carry the builder's local account, uid and build timestamps.
// Re-encode only the headers using portable, reproducible metadata. Never
// extract untrusted paths to disk. Reject unrecognized new package layouts.
const magic = Buffer.from('!<arch>\n');
const fixedDate = new Date('2000-01-01T00:00:00Z');
const isEmpty = (data) => data.every((byte) => byte === 0);
function arMembers(bytes) {
  check(bytes.subarray(0, 8).equals(magic), 'Invalid IPK signature');
  let start = magic.length;
  const members = new Map();
  for (const name of ['debian-binary', 'control.tar.gz', 'data.tar.gz']) {
    const header = bytes.toString('ascii', start, start + 60);
    const size = Number(header.slice(48, 58).trim());
    start += 60;
    check(
      header.slice(0, 16).trim() === name &&
        header.endsWith('`\n') &&
        Number.isSafeInteger(size) &&
        size > 0 &&
        start + size <= bytes.length,
      'Invalid IPK member'
    );
    members.set(name, bytes.subarray(start, start + size));
    start += size + (size % 2);
  }
  check(
    start === bytes.length &&
      members.get('debian-binary').toString() === '2.0\n',
    'Unexpected IPK payload'
  );
  return members;
}

function tarMembers(bytes, verifyOwners) {
  const raw = gunzipSync(bytes, { maxOutputLength: 128 * 1024 * 1024 });
  const entries = new Map();
  let offset = 0;
  while (offset + 512 <= raw.length) {
    const header = new Header(raw, offset);
    if (header.nullBlock) break;
    const { path, size, type } = header;
    check(
      header.cksumValid &&
        ['File', 'Directory'].includes(type) &&
        !header.linkpath &&
        Number.isSafeInteger(size) &&
        size >= 0 &&
        !entries.has(path) &&
        !/^\/|\\|(^|\/)\.{1,2}(\/|$)|[\x00-\x1f]/.test(path),
      'Unexpected file or malformed tar header'
    );
    if (verifyOwners) {
      check(
        header.uid === 0 &&
          header.gid === 0 &&
          header.uname === 'root' &&
          header.gname === 'root',
        'Unexpected build account in IPK'
      );
    }
    offset += 512;
    entries.set(path, { type, data: raw.subarray(offset, offset + size) });
    offset += Math.ceil(size / 512) * 512;
  }
  check(
    offset + 1024 <= raw.length && isEmpty(raw.subarray(offset)),
    'Truncated IPK payload or unexpected trailing data'
  );
  return entries;
}

function portableTar(bytes) {
  const entries = tarMembers(bytes, false);
  const chunks = [];
  for (const path of [...entries.keys()].sort()) {
    const { type, data } = entries.get(path);
    const header = new Header({
      path,
      type,
      mode: type === 'Directory' ? 0o755 : 0o644,
      size: data.length,
      uid: 0,
      gid: 0,
      uname: 'root',
      gname: 'root',
      mtime: fixedDate,
    });
    check(!header.encode(), 'Asset name exceeds the portable tar limit');
    chunks.push(
      header.block,
      data,
      Buffer.alloc((512 - (data.length % 512)) % 512)
    );
  }
  chunks.push(Buffer.alloc(1024));
  return gzipSync(Buffer.concat(chunks), { level: 9 });
}

export function portableIpk(bytes) {
  const output = [magic];
  for (const [name, raw] of arMembers(bytes)) {
    const data = name === 'debian-binary' ? raw : portableTar(raw);
    const header =
      name.padEnd(16) +
      String(+fixedDate / 1000).padEnd(12) +
      '0     0     100644  ' +
      String(data.length).padEnd(10) +
      '`\n';
    output.push(Buffer.from(header), data);
    if (data.length % 2) output.push(Buffer.from('\n'));
  }
  return Buffer.concat(output);
}

const blockedFiles =
  /(?:^|\/)\.|\.(?:map|pem|p8|cer|key|p12|mobileprovision|provisionprofile|env|ipa|log|har|tsbuildinfo)$/i;
const blockedPatterns = [
  /AIza[\w-]{35}|gh[oprsu]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{60,}|-----BEGIN [A-Z ]*PRIVATE KEY-----/,
  /(?:\/Users\/[^/\s]+\/(?:Documents|Desktop|Projects|Library|Downloads)\/|\/private\/var\/folders\/|[A-Z]:\\Users\\[^\\]+\\)/i,
  /sourceMappingURL=data:|[?&](?:api_?key|access_?token)=[a-zA-Z0-9_-]{16,}/i,
  /["'](?:ApiKey|AccessToken|Authorization|Password|ClientSecret)["']\s*:\s*["'][a-zA-Z0-9_.+-]{16,}["']/i,
];
export function inspectAsset(name, bytes) {
  const contents = bytes.toString('latin1');
  check(
    !blockedFiles.test(name) &&
      !blockedPatterns.some((pattern) => pattern.test(contents)) &&
      !contents.includes(root) &&
      !contents.includes(homedir() + '/') &&
      !contents.includes('io.github.viren070.aiostreams.service'),
    'Unsafe asset, provider key, local path, source map or stale service ID in package'
  );
}

export function verifyIpk(bytes, onAppFile) {
  const pkg = arMembers(bytes);
  const files = new Map();
  const app = `usr/palm/applications/${appId}/`;
  const service = `usr/palm/services/${serviceId}/`;
  const meta = `usr/palm/packages/${appId}/packageinfo.json`;
  for (const archive of ['control.tar.gz', 'data.tar.gz']) {
    for (const [name, { type, data }] of tarMembers(pkg.get(archive), true)) {
      if (type === 'Directory') continue;
      check(
        archive === 'control.tar.gz'
          ? name === 'control'
          : name.startsWith(app) || name.startsWith(service) || name === meta,
        'Unexpected file outside the SamStream app and companion service'
      );
      inspectAsset(name, data);
      files.set(name, data);
    }
  }
  const required = (path) => {
    const data = files.get(path);
    check(data?.length, 'Missing required SamStream file');
    return data;
  };
  const json = (path) => {
    try {
      return JSON.parse(required(path));
    } catch {
      throw new Error('Missing or malformed package manifest');
    }
  };
  const control = required('control').toString().split('\n');
  const info = json(meta);
  const manifest = json(app + 'appinfo.json');
  const companion = json(service + 'package.json');
  const services = json(service + 'services.json');
  check(
    control.includes('Package: ' + appId) &&
      control.includes('Version: ' + version) &&
      control.includes('Architecture: all') &&
      info.id === appId &&
      info.app === appId &&
      info.version === version &&
      info.services?.length === 1 &&
      info.services[0] === serviceId &&
      manifest.id === appId &&
      manifest.title === 'SamStream' &&
      manifest.type === 'web' &&
      (manifest.requiredPermissions?.length ?? 0) === 0 &&
      (manifest.requiredACG?.length ?? 0) === 0 &&
      manifest.version === version &&
      manifest.main === 'index.html' &&
      manifest.disableBackHistoryAPI &&
      manifest.resolution === '1280x720',
    'Unexpected app identity or target'
  );
  check(
    companion.name === serviceId &&
      companion.version === version &&
      companion.main === 'service.js' &&
      services.id === serviceId &&
      services.services?.length === 1 &&
      services.services[0].name === serviceId &&
      required(service + 'service.js').includes(`new Service('${serviceId}')`),
    'Mismatched LG companion service'
  );
  for (const [file, size] of [
    [manifest.icon, 80],
    [manifest.largeIcon, 130],
  ]) {
    const png = required(app + file);
    check(
      png.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex')) &&
        png.readUInt32BE(16) === size &&
        png.readUInt32BE(20) === size,
      'Incorrect LG launcher icon'
    );
  }
  required(app + 'boot.js');
  check(
    required(app + 'LICENSE.txt').equals(readFileSync(join(root, 'LICENSE'))) &&
      required(app + 'SOURCE.txt').includes(
        `github.com/Samin12/SamStream/tree/samstream-webos-v${version}/lg`
      ),
    'Missing license or versioned source location'
  );
  const html = required(app + manifest.main).toString();
  check(
    /<head[^>]*>\s*<script src="boot.js"><\/script>/.test(html),
    'Missing TV startup script'
  );
  for (const [, url] of html.matchAll(
    /(?:src|href)=["']([^"']+\.(?:js|css))["']/g
  )) {
    required(app + url.replace(/^\.\//, ''));
  }
  check(
    [...files].some(
      ([path, data]) =>
        path.startsWith(app) &&
        path.endsWith('.js') &&
        data.includes(`luna://${serviceId}/fetch`)
    ),
    'Missing webOS media service URI'
  );
  if (onAppFile) {
    for (const [name, data] of files)
      if (name.startsWith(app)) onAppFile(name.slice(app.length), data);
  }
  return { files: files.size, sha256: digest(bytes) };
}

if (import.meta.main) {
  const path = process.argv[2] ?? join(import.meta.dirname, 'out', filename);
  const samples = new Set([
    'demo-moon-hd.mp4',
    'demo-moon-mkv.mkv',
    'NOTICE.md',
  ]);
  const { files, sha256 } = verifyIpk(readFileSync(path), (name, data) => {
    if (!name.startsWith('sample/')) return;
    const asset = name.slice('sample/'.length);
    check(
      samples.delete(asset) &&
        data.equals(readFileSync(join(root, 'apple/DemoResources', asset))),
      'Unexpected demo content'
    );
  });
  check(!samples.size, 'Incomplete demo or sample credits');
  check(
    readFileSync(path + '.sha256', 'utf8').trim() ===
      sha256 + '  ' + basename(path),
    'SHA-256 checksum mismatch'
  );
  console.log(`Verified ${filename} · ${files} files · SHA-256 ${sha256}`);
}
