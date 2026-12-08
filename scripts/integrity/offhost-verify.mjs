// Off-host witness for the PesoBackup integrity checkpoints. Runs on a machine OTHER than the server.
// Keeps its own append-only copy, checks every Ed25519 signature against a pinned public key, and
// fails if the server's history was shortened or rewritten, or if the verifier has stopped running.
//
//   node offhost-verify.mjs --ssh hasto@HOST --identity <key file> --pubkey <base64>   (first run)
//   node offhost-verify.mjs --ssh hasto@HOST --identity <key file>                     (later runs)
//
// The checkpoint log holds chain positions and hashes only: no names, amounts or secrets.
// Exit code: 0 clean, 2 problem found, 1 could not check.
import { execFileSync } from 'node:child_process';
import { createHash, createPublicKey, verify } from 'node:crypto';
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

const args = Object.fromEntries(process.argv.slice(2).join(' ').split('--').filter(Boolean)
  .map((a) => [a.slice(0, a.indexOf(' ')), a.slice(a.indexOf(' ') + 1).trim()]));
const dir = args.dir || join(homedir(), 'PesoBackup-integrity-checkpoints');
const maxAge = Number(args['max-age-minutes'] || 15);
const stateDir = '/var/lib/pesowise-integrity';

function remote(path) {
  const ssh = ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20'];
  if (args.identity) ssh.push('-i', args.identity);
  return execFileSync('ssh', [...ssh, args.ssh, `sudo -n cat ${path}`], { encoding: 'utf8', maxBuffer: 1 << 28 });
}

function finish(code, message) {
  mkdirSync(dir, { recursive: true });
  const line = `${new Date().toISOString()} ${code === 0 ? 'OK' : code === 2 ? 'PROBLEM' : 'COULD-NOT-CHECK'} ${message}`;
  appendFileSync(join(dir, 'witness.log'), line + '\n');
  console.log(line);
  process.exit(code);
}

try {
  mkdirSync(dir, { recursive: true });
  const pubPath = join(dir, 'pubkey.txt');
  if (!existsSync(pubPath)) {
    if (!args.pubkey) finish(1, 'first run needs --pubkey (take it from DOC-169, not from the server)');
    writeFileSync(pubPath, args.pubkey);
  }
  const key = createPublicKey({ key: Buffer.from(readFileSync(pubPath, 'utf8').trim(), 'base64'), format: 'der', type: 'spki' });

  const read = (text) => text.split('\n').filter(Boolean);
  const lines = read(args.source ? readFileSync(args.source, 'utf8') : remote(`${stateDir}/checkpoints.jsonl`));
  const copy = join(dir, 'checkpoints.jsonl');
  const mine = existsSync(copy) ? read(readFileSync(copy, 'utf8')) : [];

  if (lines.length < mine.length) finish(2, `server has ${lines.length} checkpoints, this copy has ${mine.length}: history was removed`);
  const changed = mine.findIndex((l, i) => l !== lines[i]);
  if (changed >= 0) finish(2, `checkpoint ${changed + 1} on the server differs from the copy kept here: history was rewritten`);

  let prev = '';
  let last;
  lines.forEach((line, i) => {
    const m = line.match(/^\{"body":(.*),"sig":"([A-Za-z0-9+/=]+)"\}$/);
    if (!m || !verify(null, Buffer.from(m[1]), key, Buffer.from(m[2], 'base64'))) finish(2, `checkpoint ${i + 1} has an invalid signature`);
    const body = JSON.parse(m[1]);
    if (body.prev !== prev) finish(2, `checkpoint ${i + 1} does not follow the one before it`);
    if (last) {
      for (const [chain, [seq]] of Object.entries(last.heads)) {
        if (!body.heads[chain] || body.heads[chain][0] < seq) finish(2, `checkpoint ${i + 1} moves a chain backwards`);
      }
    }
    prev = createHash('sha256').update(line).digest('hex');
    last = body;
  });
  if (!last) finish(2, 'the server has no checkpoint at all');

  const fresh = lines.slice(mine.length);
  if (fresh.length) appendFileSync(copy, fresh.join('\n') + '\n');

  if (!args.source) {
    const at = JSON.parse(remote(`${stateDir}/state.json`)).runs?.quick?.at;
    const age = at ? Math.round((Date.now() - Date.parse(at)) / 60000) : Infinity;
    if (!(age <= maxAge)) finish(2, `the verifier has not completed a quick check for ${age} minutes`);
  }
  finish(0, `${lines.length} signed checkpoints verified (${fresh.length} new), ${last.events} ledger entries, newest ${last.at}`);
} catch (error) {
  finish(1, String(error.message || error).split('\n')[0]);
}
