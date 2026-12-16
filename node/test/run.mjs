#!/usr/bin/env node
// Offline tests for protect-local.mjs. No device, no DB, no network.
// Run: node node/test/run.mjs
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  signHS256, verifyHS256, applyEdits, editsFor, PatchError,
  featureSet, candidateSecrets, discoverSecret, BE_MARKER, FE_MARKER, STOCK,
} from '../protect-local.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const REF = path.resolve(here, '../../reference/Protect-7.3.70-vs-7.3.74/gateway-7.3.74');
const node = process.execPath;

let pass = 0, fail = 0;
const ok = (name, cond) => { if (cond) { pass++; console.log(`  ok   ${name}`); } else { fail++; console.log(`  FAIL ${name}`); } };
const throws = (name, fn, re) => { try { fn(); fail++; console.log(`  FAIL ${name} (no throw)`); } catch (e) { const good = !re || re.test(e.message); if (good) { pass++; console.log(`  ok   ${name}`); } else { fail++; console.log(`  FAIL ${name} (${e.message})`); } } };

console.log('JWT');
{
  // Known-answer: the canonical jwt.io HS256 token (proves byte-for-byte HS256 compat).
  const jwtIo = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c';
  const secret = 'your-256-bit-secret';
  let payload; try { payload = verifyHS256(jwtIo, secret); } catch { payload = null; }
  ok('verifies a real jsonwebtoken HS256 token', payload && payload.name === 'John Doe' && payload.sub === '1234567890');
  throws('rejects that token under the wrong secret', () => verifyHS256(jwtIo, 'nope'), /signature/);

  // Roundtrip like the device: sign {status:vid} with the NVR id, verify, read status.
  const tok = signHS256({ status: 'v7.3.31' }, 'NVRDEVICEID123');
  ok('sign→verify roundtrip returns status', verifyHS256(tok, 'NVRDEVICEID123').status === 'v7.3.31');
  ok('signed token carries iat (jsonwebtoken-shaped)', typeof verifyHS256(tok, 'NVRDEVICEID123').iat === 'number');
  throws('tampered payload fails verification', () => {
    const [h, , s] = tok.split('.');
    const forged = Buffer.from(JSON.stringify({ status: 'forged' })).toString('base64url');
    verifyHS256(`${h}.${forged}.${s}`, 'NVRDEVICEID123');
  }, /signature/);
}

console.log('feature parsing');
{
  const all = featureSet(undefined);
  ok('no --features = all on', all.smart && all.face && all.lpr);
  const f = featureSet('face,lpr');
  ok('--features face,lpr selects those only', !f.smart && f.face && f.lpr);
  ok('aliases map (sd/fr/plate)', (() => { const x = featureSet('sd,fr,plate'); return x.smart && x.face && x.lpr; })());
  throws('unknown feature rejected', () => featureSet('eyes'), /unknown feature/);
}

console.log('secret discovery');
{
  const nvr = { id: 'abc', mac: 'AA:BB:CC:11:22:33', unrelated: 'x' };
  const secrets = candidateSecrets(nvr, undefined);
  ok('derives colon-stripped / case variants of mac', secrets.includes('aabbcc112233') && secrets.includes('AABBCC112233'));
  // Simulate an existing acceptance token signed with one real-but-unknown variant.
  const realSecret = 'aabbcc112233';
  const agreement = { data: signHS256({ status: 'vX' }, realSecret), actualVersion: 'vX' };
  const disc = discoverSecret(agreement, secrets);
  ok('discovers the secret that verifies an existing token', disc.verified && disc.secret === realSecret);
  const none = discoverSecret({ data: null }, secrets);
  ok('no existing token = not verified (refuse path)', !none.verified && none.secret === null);
}

console.log('code patch against real stock bundles');
const bundles = { 'service.js': path.join(REF, 'service.js'), 'swai-7.3.31.js': path.join(REF, 'swai-7.3.31.js') };
const haveRef = fs.existsSync(bundles['service.js']) && fs.existsSync(bundles['swai-7.3.31.js']);
if (!haveRef) { console.log('  SKIP (reference bundles not found at ' + REF + ')'); }
else {
  const be = fs.readFileSync(bundles['service.js'], 'utf8');
  const fe = fs.readFileSync(bundles['swai-7.3.31.js'], 'utf8');
  ok('stock service.js matches recorded hash', require_sha(bundles['service.js']) === STOCK['service.js']);
  ok('stock swai matches recorded hash', require_sha(bundles['swai-7.3.31.js']) === STOCK['swai-7.3.31.js']);

  for (const profile of ['full', 'base']) {
    const { be: beEdits, fe: feEdits } = editsFor(profile);
    const bePatched = applyEdits('service.js', be, beEdits);
    const fePatched = applyEdits('swai', fe, feEdits);
    ok(`${profile}: BE marker present after patch`, bePatched.includes(BE_MARKER));
    ok(`${profile}: FE marker present after patch`, fePatched.includes(FE_MARKER));
    throws(`${profile}: BE patch is idempotent (refuses double-apply)`, () => applyEdits('service.js', bePatched, beEdits), /already present/);
    // node --check the patched output.
    for (const [nm, content] of [['service.js', bePatched], ['swai.js', fePatched]]) {
      const tmp = path.join(os.tmpdir(), `pl-${profile}-${nm}`);
      fs.writeFileSync(tmp, content);
      const r = spawnSync(node, ['--check', tmp], { encoding: 'utf8' });
      ok(`${profile}: node --check passes on patched ${nm}`, r.status === 0);
      fs.unlinkSync(tmp);
    }
  }
  // Anchor-miss on a non-matching build must throw (fail-safe path returns stock upstream).
  throws('missing anchor throws (fail-safe)', () => applyEdits('x', 'unrelated content', editsFor('full').be), /anchor found 0/);
}

function require_sha(p) {
  const r = spawnSync(node, ['-e', `const c=require('crypto'),f=require('fs');process.stdout.write(c.createHash('sha256').update(f.readFileSync(process.argv[1])).digest('hex'))`, p], { encoding: 'utf8' });
  return r.stdout.trim();
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
