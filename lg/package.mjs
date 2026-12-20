// SPDX-License-Identifier: AGPL-3.0-only
import { execFileSync } from 'node:child_process';
import {
  copyFileSync,
  cpSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { basename, join, resolve } from 'node:path';
import {
  appId,
  cli,
  filename,
  portableIpk,
  root,
  serviceId,
  verifyIpk,
  version,
} from './verify.mjs';

const tv = join(root, 'packages/smart-tv');
const icon = join(
  root,
  'apple/Assets/iOS.xcassets/AppIcon.appiconset/SamStream.png'
);
const load = (path) => readFileSync(path, 'utf8');
const json = (path, value) =>
  writeFileSync(path, JSON.stringify(value, null, 2) + '\n');

// The LG package reuses upstream's streaming service. Require each integration
// point exactly once, so an incompatible upstream revision stops the build.
function replaceOnce(source, anchor, replacement) {
  const pieces = source.split(anchor);
  if (pieces.length !== 2)
    throw new Error(
      'Upstream LG template changed. Review the SamStream integration.'
    );
  return pieces.join(replacement);
}

// These functions are included verbatim in the TV's Node service. Use only
// language features supported by the Node runtime on webOS 23.
function validRequest(target, headers, method, body) {
  if (
    target.protocol !== 'https:' ||
    target.username ||
    target.password ||
    target.hash
  )
    return false;
  const keys = Object.keys(headers);
  if (
    keys.length > 16 ||
    keys.some(
      (key) =>
        typeof headers[key] !== 'string' ||
        !/^[\x20-\x7e]{0,8192}$/.test(headers[key])
    )
  )
    return false;
  if (method === 'GET') {
    const names = keys.map((key) => key.toLowerCase());
    const range = keys.find((key) => key.toLowerCase() === 'range');
    return (
      body === undefined &&
      new Set(names).size === names.length &&
      names.every((key) =>
        [
          'range',
          'accept',
          'user-agent',
          'authorization',
          'referer',
          'origin',
          'x-emby-token',
          'x-mediabrowser-token',
        ].includes(key)
      ) &&
      !!range &&
      /^bytes=\d{1,16}-\d{1,16}$/.test(headers[range])
    );
  }
  // The only POST the companion handles is the public trailer lookup.
  if (
    method !== 'POST' ||
    target.href !==
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false' ||
    typeof body !== 'string' ||
    body.length > 16384 ||
    !keys.every((key) =>
      [
        'content-type',
        'user-agent',
        'origin',
        'referer',
        'x-youtube-client-name',
        'x-youtube-client-version',
        'x-goog-visitor-id',
      ].includes(key.toLowerCase())
    )
  )
    return false;
  try {
    const payload = JSON.parse(body);
    return (
      /^[a-zA-Z0-9_-]{11}$/.test(payload.videoId) && !!payload.context.client
    );
  } catch {
    return false;
  }
}

function redirectedRequest(location, target, headers, method) {
  if (method !== 'GET')
    throw new Error('Refused to redirect a trailer request');
  const next = new URL(location, target);
  // A CDN gets the requested range only. No authorization, tokens, referring
  // addresses or cookies travel across origins, even on a 307 or 308.
  const kept = {};
  for (const key of Object.keys(headers)) {
    if (next.origin === target.origin || key.toLowerCase() === 'range')
      kept[key] = headers[key];
  }
  return { address: next.href, options: { headers: kept, method: 'GET' } };
}

export function serviceSource() {
  const original = load(join(tv, 'webos-service/service.js'));
  let text = replaceOnce(
    original,
    "new Service('io.github.viren070.aiostreams.service')",
    `new Service('${serviceId}')`
  );
  text = replaceOnce(
    text,
    'const MAX_REDIRECTS = 8;',
    `${validRequest}\n\n${redirectedRequest}\n\nconst MAX_REDIRECTS = 8;`
  );
  text = replaceOnce(
    text,
    "if (!lib) return failed(new Error('Only http and https can be read'));",
    "if (!lib || !validRequest(target, headers, method, body)) return failed(new Error('Invalid TV media request'));"
  );
  // The upstream redirect block uses host comparison, which ignores the
  // protocol, and forwards non-Authorization credentials to a new host.
  const redirect =
    /const next = new URL\(location, target\)\.href;[\s\S]+?(?=\n      }\n      answer\(response,)/;
  const originalRedirect = text.match(redirect)?.[0];
  if (!originalRedirect)
    throw new Error('Review the new upstream redirect handling');
  text = replaceOnce(
    text,
    originalRedirect,
    `let next;
        try {
          next = redirectedRequest(location, target, headers, method);
        } catch (error) {
          return failed(error);
        }
        return get(next.address, next.options, hops + 1, answer, failed);`
  );
  // A fetch error can contain a signed URL. Keep it out of UI and crash logs.
  return replaceOnce(
    text,
    'errorText: error.message,',
    "errorText: 'TV media request failed',"
  );
}

function stageApp(dist, destination, env) {
  cpSync(dist, destination, {
    recursive: true,
    filter(path) {
      if (lstatSync(path).isSymbolicLink())
        throw new Error('Unexpected symlink in web assets');
      return basename(path) !== '.DS_Store';
    },
  });
  const template = JSON.parse(load(join(tv, 'webos/appinfo.json')));
  json(join(destination, 'appinfo.json'), {
    ...template,
    id: appId,
    title: 'SamStream',
    vendor: 'SamStream',
    version,
    iconColor: '#070707',
    bgColor: '#070707',
  });
  for (const [file, size] of [
    [template.icon, 80],
    [template.largeIcon, 130],
  ]) {
    const path = join(destination, file);
    if (process.platform === 'darwin')
      execFileSync('sips', ['-Z', String(size), icon, '--out', path], { env });
    else
      execFileSync(
        'magick',
        [icon, '-resize', `${size}x${size}`, '-strip', path],
        { env }
      );
  }
  copyFileSync(join(tv, 'boot.js'), join(destination, 'boot.js'));
  const page = join(destination, 'index.html');
  writeFileSync(
    page,
    replaceOnce(load(page), '<head>', '<head><script src="boot.js"></script>')
  );
  copyFileSync(join(root, 'LICENSE'), join(destination, 'LICENSE.txt'));
  writeFileSync(
    join(destination, 'SOURCE.txt'),
    [
      `SamStream ${version} for LG webOS · GNU AGPL v3`,
      `Source and build instructions are available at https://github.com/Samin12/SamStream/tree/samstream-webos-v${version}/lg`,
      'Based on AIOStreams by Viren070 and contributors.',
      'https://github.com/Viren070/AIOStreams',
      '',
    ].join('\n')
  );
}

function stageService(destination) {
  mkdirSync(destination);
  const description = 'Fetches media ranges and trailer metadata for SamStream';
  const pkg = JSON.parse(load(join(tv, 'webos-service/package.json')));
  const manifest = JSON.parse(load(join(tv, 'webos-service/services.json')));
  json(join(destination, 'package.json'), {
    ...pkg,
    name: serviceId,
    description,
    version,
  });
  json(join(destination, 'services.json'), {
    ...manifest,
    id: serviceId,
    description,
    services: [{ name: serviceId }],
  });
  writeFileSync(join(destination, 'service.js'), serviceSource());
}

export function buildPackage(dist, out) {
  mkdirSync(out, { recursive: true });
  const staging = mkdtempSync(resolve(out, '.stage-'));
  // LG's CLI creates a device configuration, even for offline builds. Run it
  // in its own disposable home so no real TV keys or device list are read.
  const env = {
    PATH: process.env.PATH,
    HOME: staging,
    APPDATA: staging,
    TMPDIR: staging,
    TMP: staging,
    TEMP: staging,
    TZ: 'UTC',
    COPYFILE_DISABLE: '1',
  };
  try {
    const app = join(staging, 'app');
    const service = join(staging, 'service');
    stageApp(dist, app, env);
    stageService(service);
    execFileSync(
      process.execPath,
      [
        join(cli, 'bin/ares-package.js'),
        app,
        service,
        '--outdir',
        staging,
        '--no-minify',
      ],
      { cwd: staging, env }
    );
    const bytes = portableIpk(
      readFileSync(join(staging, `${appId}_${version}_all.ipk`))
    );
    const result = verifyIpk(bytes);
    writeFileSync(join(out, filename), bytes);
    writeFileSync(
      join(out, filename + '.sha256'),
      result.sha256 + '  ' + filename + '\n'
    );
    return result;
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }
}

if (import.meta.main) {
  const { files, sha256 } = buildPackage(
    join(root, 'packages/web/dist-samstream-webos'),
    join(import.meta.dirname, 'out')
  );
  console.log(`Built lg/out/${filename} · ${files} files · SHA-256 ${sha256}`);
}
