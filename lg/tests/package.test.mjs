// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { EventEmitter } from 'node:events';
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';
import { buildPackage, serviceSource } from '../package.mjs';
import {
  appId,
  cli,
  filename,
  inspectAsset,
  root,
  serviceId,
  verifyIpk,
} from '../verify.mjs';

test('the LG CLI recognizes a reproducible package and service, with portable metadata', (t) => {
  const parent = join(root, '.local/lg');
  mkdirSync(parent, { recursive: true });
  const dir = mkdtempSync(join(parent, 'ipk-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const dist = join(dir, 'dist');
  mkdirSync(dist);
  writeFileSync(
    join(dist, 'index.html'),
    '<!doctype html><html><head><script src="./app.js"></script></head><body>SamStream</body></html>'
  );
  writeFileSync(
    join(dist, 'app.js'),
    `window.uri = "luna://${serviceId}/fetch";`
  );
  const first = buildPackage(dist, join(dir, 'one'));
  const second = buildPackage(dist, join(dir, 'two'));
  const file = join(dir, 'one', filename);
  assert.equal(first.sha256, second.sha256);
  assert.equal(
    readFileSync(file + '.sha256', 'utf8'),
    first.sha256 + '  ' + filename + '\n'
  );
  const info = execFileSync(
    process.execPath,
    [join(cli, 'bin/ares-package.js'), '--info', file],
    {
      cwd: dir,
      encoding: 'utf8',
      env: { PATH: process.env.PATH, HOME: dir, TMPDIR: dir, APPDATA: dir },
    }
  );
  assert.ok(info.includes('app: ' + appId));
  assert.ok(info.includes('id: ' + serviceId));
  assert.ok(info.includes('main: service.js'));
  const bytes = readFileSync(file);
  assert.deepEqual(verifyIpk(bytes), first);
  assert.throws(() => verifyIpk(bytes.subarray(0, -123)));
  writeFileSync(join(dist, 'app.js'), 'window.uri = "missing";');
  assert.throws(() => buildPackage(dist, join(dir, 'invalid')), /service URI/);
});

test('reject map files, credentials, repository paths and embedded keys without logging their value', () => {
  for (const [name, text] of [
    ['page.js.map', '{}'],
    ['static/.env', 'sample'],
    ['static/test.p12', 'test'],
    ['chunk.js', root + '/src/entry.ts'],
    ['chunk.js', 'AIza' + 'x'.repeat(35)],
    ['chunk.js', '?api_key=' + 'a'.repeat(28)],
    ['chunk.js', '//# sourceMappingURL=data:application/json;base64,AA=='],
  ]) {
    assert.throws(
      () => inspectAsset(name, Buffer.from(text)),
      (error) =>
        /Unsafe asset/.test(error.message) && !error.message.includes(text)
    );
  }
  inspectAsset('chunk.js', Buffer.from('fetch("/Users/Me")'));
});

// Exercise exactly the service staged into the IPK. Neither the network nor
// a real TV is used by this in-memory transport.
function request(payload, redirects = []) {
  const calls = [];
  const answers = [];
  let receive;
  class Service {
    constructor(id) {
      assert.equal(id, serviceId);
    }
    register(name, handler) {
      assert.equal(name, 'fetch');
      receive = handler;
    }
  }
  const transport = {
    Agent: class {},
    request(options, done) {
      const outgoing = new EventEmitter();
      outgoing.setTimeout = () => {};
      outgoing.end = () => {
        calls.push(options);
        const response = new EventEmitter();
        response.resume = () => {};
        const location = redirects.shift();
        response.statusCode = location ? 307 : 206;
        response.headers = { location };
        done(response);
        if (!location) {
          response.emit('data', Buffer.from('example'));
          response.emit('end');
        }
      };
      return outgoing;
    },
  };
  runInNewContext(serviceSource(), {
    Buffer,
    require: (id) =>
      ({
        http: transport,
        https: transport,
        url: { URL },
        'webos-service': Service,
      })[id],
  });
  receive({
    uniqueToken: 'fixture',
    payload,
    respond: (answer) => answers.push(answer),
  });
  return { calls, answers, last: answers.at(-1) };
}

const source = 'https://library.invalid/file.mkv';
const range = { Range: 'bytes=0-4095' };
const credentials = {
  ...range,
  Authorization: 'fixture',
  'X-Emby-Token': 'local-test',
};

test('caption reads preserve same-origin headers, strip them on a CDN and stream response bytes', () => {
  const { calls, answers, last } = request(
    { url: source, headers: credentials },
    ['/next', 'https://cdn.invalid/file', 'https://library.invalid/final']
  );
  assert.equal(calls.length, 4);
  assert.deepEqual({ ...calls[1].headers }, credentials);
  assert.deepEqual({ ...calls[2].headers }, range);
  assert.deepEqual({ ...calls[3].headers }, range);
  assert.equal(Buffer.from(answers[1].data, 'base64').toString(), 'example');
  assert.equal(last.done, true);
});

test('reject unsafe hops, arbitrary verbs, invalid ranges and unexpected headers', () => {
  for (const hop of [
    'http://library.invalid/same-host',
    'https://a:b@cdn.invalid/',
    'file:///fixture',
    'https://[',
  ]) {
    const { calls, last } = request({ url: source, headers: credentials }, [
      hop,
    ]);
    assert.equal(calls.length, 1);
    assert.equal(last.fetchFailed, true);
    assert.ok(!last.errorText.includes(hop));
  }
  for (const extra of [
    { method: 'PUT' },
    { method: 'POST', body: '{}' },
    { headers: {} },
    { headers: { Range: 'not-a-range' } },
    { headers: { ...range, Host: 'unrelated.invalid' } },
    { url: 'http://library.invalid/file' },
  ]) {
    const { calls, last } = request({ url: source, headers: range, ...extra });
    assert.equal(calls.length, 0);
    assert.equal(last.fetchFailed, true);
  }
});

test('only the keyless trailer metadata request may POST and its body never redirects', () => {
  const payload = {
    method: 'POST',
    url: 'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
    headers: { 'Content-Type': 'application/json', 'User-Agent': 'fixture' },
    body: JSON.stringify({ videoId: 'A'.repeat(11), context: { client: {} } }),
  };
  assert.equal(request(payload).last.done, true);
  assert.equal(
    request({ ...payload, url: payload.url + '&key=test' }).calls.length,
    0
  );
  assert.equal(
    request({ ...payload, url: 'https://other.invalid/' }).calls.length,
    0
  );
  const redirected = request(payload, ['https://cdn.invalid/']);
  assert.equal(redirected.calls.length, 1);
  assert.equal(redirected.last.fetchFailed, true);
});

test('the page, Luna service and caption reader preserve bytes and never restore credentials on another origin', async () => {
  const web = join(root, 'packages/web');
  const ts = createRequire(join(web, 'package.json'))('typescript');
  function module(path, imports = {}, globals = {}) {
    const exports = {};
    const code = ts.transpileModule(
      readFileSync(join(web, 'src/lib', path), 'utf8'),
      {
        compilerOptions: {
          module: ts.ModuleKind.CommonJS,
          target: ts.ScriptTarget.ES2022,
        },
      }
    ).outputText;
    runInNewContext(code, {
      exports,
      URL,
      ...globals,
      __SAMSTREAM_WEBOS__: true,
      require: (id) => imports[id],
    });
    return exports;
  }
  const { rangeReader } = module('subtitles/embedded/reads.ts', {
    '@/lib/byte-reader': module('byte-reader.ts'),
  });
  for (const next of [
    'https://library.invalid/next',
    'https://cdn.invalid/next',
  ]) {
    const calls = [];
    class PalmServiceBridge {
      call(uri, json) {
        assert.equal(uri, `luna://${serviceId}/fetch`);
        const payload = JSON.parse(json);
        calls.push(payload.url);
        const { answers } = request(payload, [next]);
        for (const answer of answers)
          this.onservicecallback(JSON.stringify(answer));
      }
      cancel() {}
    }
    const { serviceFetch } = module(
      'hosts/webos/service.ts',
      {},
      {
        window: { PalmServiceBridge },
        atob,
        ReadableStream,
        Response,
      }
    );
    const reader = rangeReader(source, credentials, serviceFetch);
    assert.equal(Buffer.from(await reader.read(0, 2)).toString(), 'ex');
    assert.equal(Buffer.from(await reader.read(2, 2)).toString(), 'ex');
    assert.deepEqual(calls, [
      source,
      new URL(next).origin === new URL(source).origin ? next : source,
    ]);
  }
});
