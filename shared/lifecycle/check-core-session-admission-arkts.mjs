#!/usr/bin/env node
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const sourceDir = join(
  root, 'harmony', 'entry', 'src', 'main', 'ets', 'services', 'connection',
);
const temp = mkdtempSync(join(tmpdir(), 'sc-core-admission-arkts-'));
writeFileSync(join(temp, 'AdmissionContract.ts'),
  readFileSync(join(sourceDir, 'AdmissionContract.ets'), 'utf8'));
writeFileSync(join(temp, 'MissingAdmissionNapi.ts'), `
export interface CoreAdmissionHandle { readonly marker: never; }
export default {};
`);
const source = readFileSync(join(sourceDir, 'CoreSessionAdmission.ets'), 'utf8')
  .replaceAll("from 'libsuperconnect.so'", "from './MissingAdmissionNapi.ts'")
  .replaceAll("from './AdmissionContract'", "from './AdmissionContract.ts'");
writeFileSync(join(temp, 'CoreSessionAdmission.ts'), source);

const contract = await import(join(temp, 'AdmissionContract.ts'));
const active = await import(join(temp, 'CoreSessionAdmission.ts'));
const admission = new active.CoreSessionAdmission(4);
if (admission.isAvailable()) throw new Error('missing NAPI must not admit clients');
const accepted = admission.apply({ kind: contract.AdmissionEventKind.Accepted, id: 7 });
if (accepted.length !== 1 || accepted[0].kind !== contract.AdmissionActionKind.RejectCapacity ||
    accepted[0].id !== 7) {
  throw new Error('missing NAPI did not fail closed on Accepted');
}
if (admission.apply({ kind: contract.AdmissionEventKind.Authenticated, id: 7 }).length !== 0 ||
    admission.activeId() !== -1) {
  throw new Error('missing NAPI fabricated active ownership');
}
admission.dispose();
admission.dispose();
console.log('Harmony active admission NAPI: missing module fails closed');
