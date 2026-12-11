#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const commercial = join(here, '..', 'main', 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-email-activation-'));

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

async function drain() {
  for (let index = 0; index < 12; index += 1) await Promise.resolve();
}

try {
  writeFileSync(join(work, 'CommercialAccessState.ts'), readFileSync(
    join(commercial, 'CommercialAccessState.ets'), 'utf8'));
  writeFileSync(join(work, 'CommercialStoreReferenceTransport.ts'),
    'export interface HarmonyCommercialAccountSession { applicationUserName: string; authorizationHeaders(method: string, url: string, body: string): Promise<Record<string, string>>; dispose?(): void; }\n');
  const activationSource = readFileSync(join(commercial, 'CommercialEmailActivation.ets'), 'utf8')
    .replaceAll("'./CommercialStoreReferenceTransport'", "'./CommercialStoreReferenceTransport.ts'")
    .replaceAll("'./CommercialAccessState'", "'./CommercialAccessState.ts'");
  writeFileSync(join(work, 'CommercialEmailActivation.ts'), activationSource);
  const api = await import(join(work, 'CommercialEmailActivation.ts'));
  const states = await import(join(work, 'CommercialAccessState.ts'));

  const request = api.CommercialEmailActivationWire.requestCode('person@domain.example');
  assert.deepEqual(JSON.parse(request), { email: 'person@domain.example' });
  assert.throws(() => api.CommercialEmailActivationWire.requestCode('not-an-email'));
  const verify = api.CommercialEmailActivationWire.verifyCode('em_req-1', '123456');
  assert.deepEqual(JSON.parse(verify), { requestId: 'em_req-1', code: '123456' });
  assert.throws(() => api.CommercialEmailActivationWire.verifyCode('em_req-1', '12345'));
  assert.throws(() => api.CommercialEmailActivationWire.challenge(
    '{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"r","expiresAtUnixSeconds":1600,"resendAfterUnixSeconds":1100,"extra":1}', 1000));
  assert.throws(() => api.CommercialEmailActivationWire.session(
    '{"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"t","expiresAtUnixSeconds":1900,"grant":1}', 1000));
  assert.throws(() => api.CommercialEmailActivationWire.requestCode('用户@domain.example'),
    /commercial_email_invalid/);
  const maximumEmail = 'a'.repeat(64) + '@' + 'b'.repeat(63) + '.' + 'c'.repeat(63) + '.' + 'd'.repeat(61);
  assert.equal(maximumEmail.length, 254);
  assert.doesNotThrow(() => api.CommercialEmailActivationWire.requestCode(maximumEmail));
  assert.throws(() => api.CommercialEmailActivationWire.requestCode(maximumEmail + 'a'),
    /commercial_email_invalid/);
  const maximumRequestId = 'em_' + 'r'.repeat(61);
  assert.equal(maximumRequestId.length, 64);
  assert.doesNotThrow(() => api.CommercialEmailActivationWire.verifyCode(maximumRequestId, '123456'));
  assert.throws(() => api.CommercialEmailActivationWire.verifyCode('em_' + 'r'.repeat(62), '123456'),
    /commercial_email_code_invalid/);
  assert.throws(() => api.CommercialEmailActivationWire.verifyCode('req-1', '123456'),
    /commercial_email_code_invalid/);
  const now = 1_000_000;
  const maximumToken = 't'.repeat(2048);
  const maximumSession = JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    sessionToken: maximumToken, expiresAtUnixSeconds: now + 900 });
  assert.equal(api.CommercialEmailActivationWire.session(maximumSession, now).sessionToken.length, 2048);
  assert.throws(() => api.CommercialEmailActivationWire.session(JSON.stringify({
    contract: 'SC-EMAIL-ACTIVATION-v1', sessionToken: 't'.repeat(2049),
    expiresAtUnixSeconds: now + 900 }), now), /commercial_email_session_invalid/);
  assert.throws(() => api.CommercialEmailActivationWire.challenge(
    String.raw`{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"em_x","\u0072equestId":"em_y","expiresAtUnixSeconds":1600,"resendAfterUnixSeconds":1100}`,
    1000), /commercial_email_json_ambiguous/);

  class Transport {
    requests = [];
    sessions = [];
    requestCode(body) { const wait = deferred(); this.requests.push({ body, wait }); return wait.promise; }
    verifyCode(body) { const wait = deferred(); this.sessions.push({ body, wait }); return wait.promise; }
  }
  const transport = new Transport();
  const owner = new api.CommercialEmailActivationOwner(transport, (token, expires) =>
    new api.AuthenticatedCommercialAccountSession('opaque-account-1', token, expires, () => now));
  const snapshots = [];
  owner.onStateChanged = (snapshot) => snapshots.push(snapshot);
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.Locked);
  assert.equal(owner.snapshot().canCast, false);

  const first = owner.requestCode('person@domain.example', now);
  await drain();
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.RequestingEmailCode);
  assert.equal(JSON.parse(transport.requests[0].body).email, 'person@domain.example');
  transport.requests[0].wait.resolve(JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    requestId: 'em_req-1', expiresAtUnixSeconds: now + 600, resendAfterUnixSeconds: now + 60 }));
  await first;
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.AwaitingEmailCode);
  assert.equal(owner.snapshot().requestId, 'em_req-1');
  assert.equal(JSON.stringify(owner.snapshot()).includes('person@domain.example'), false);

  const verifyPromise = owner.verifyCode('123456', now);
  await drain();
  assert.deepEqual(JSON.parse(transport.sessions[0].body), { requestId: 'em_req-1', code: '123456' });
  transport.sessions[0].wait.resolve(JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    sessionToken: 'signed-session-1', expiresAtUnixSeconds: now + 900 }));
  assert.equal(await verifyPromise, true);
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.AccountAuthenticated);
  assert.equal(owner.snapshot().accountAuthenticated, true);
  assert.equal(owner.snapshot().grantVerified, false);
  assert.equal(owner.snapshot().canCast, false);
  const account = owner.accountSession();
  assert.equal((await account.authorizationHeaders('POST', 'https://license.example', '{}')).Authorization,
    'Bearer signed-session-1');

  // A newer request generation wins over an older, delayed response.
  const oldRequest = owner.requestCode('old@domain.example', now);
  await drain();
  const newRequest = owner.requestCode('new@domain.example', now);
  await drain();
  assert.equal(transport.requests.length, 3);
  transport.requests[1].wait.resolve(JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    requestId: 'em_old-request', expiresAtUnixSeconds: now + 600, resendAfterUnixSeconds: now + 60 }));
  await drain();
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.RequestingEmailCode);
  transport.requests[2].wait.resolve(JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    requestId: 'em_new-request', expiresAtUnixSeconds: now + 600, resendAfterUnixSeconds: now + 60 }));
  await oldRequest; await newRequest;
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.AwaitingEmailCode);
  assert.equal(owner.snapshot().requestId, 'em_new-request');

  // Cancellation invalidates a delayed verification and never turns email control into a grant.
  const delayedVerify = owner.verifyCode('654321', now);
  await drain();
  owner.cancel();
  transport.sessions[1].wait.resolve(JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    sessionToken: 'late-session', expiresAtUnixSeconds: now + 900 }));
  await delayedVerify;
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.Locked);
  assert.equal(owner.snapshot().canCast, false);
  assert.equal(owner.accountSession(), null);
  owner.dispose();
  assert.equal(owner.snapshot().stage, states.CommercialAccessStage.Locked);
  assert.ok(snapshots.some((snapshot) => snapshot.stage === states.CommercialAccessStage.AccountAuthenticated));
  assert.ok(!snapshots.some((snapshot) => snapshot.canCast === true));

  let clock = now;
  const expired = new api.AuthenticatedCommercialAccountSession(
    'opaque-account-2', 'signed-session-2', now + 10, () => clock);
  clock = now + 10;
  assert.equal(expired.isAlive(), false);
  await assert.rejects(expired.authorizationHeaders('POST', 'https://license.example', '{}'));

  process.stdout.write('Harmony email activation fixture: strict DTO/session/generation/no-unlock/parity passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
