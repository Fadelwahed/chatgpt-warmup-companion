import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { runCommand } from '../runtime.mjs';
import { execute, engineVersion } from '../warmup.mjs';
import { fakeClock, makeFixture } from './helpers.mjs';

// Engine 1.3.0: history usage and --limit, status.next occurrence, ledger pruning on a jumped clock,
// lastSlotOutcome.admission, and one later retry after a network failure before sending.
// New behaviour is reached through runCommand/execute only, so each test fails on its own on 1.2.6.

// ---- Engine 1.2.6 state validator, copied verbatim from review-130-base/runtime.mjs (rollback rule).
// The guard denies reads outside the repository, so the baseline file cannot be imported.
const validReservationId = value => typeof value === 'string' && /^res_[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(value);
const LEDGER_CAUSES = new Set(['zone_changed', 'schedule_disabled', 'compatibility_blocked', 'recovery_skip_through', 'clock_hold', 'manual_run_overlap', 'no_tick_between', 'schedule_spacing', 'no_scheduled_accounts']);
const validTime = value => typeof value === 'string' && /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(value);
const validDate = value => typeof value === 'string' && /^\d{4}-\d\d-\d\d$/.test(value) && Number.isFinite(Date.parse(value)) && new Date(Date.parse(value)).toISOString().startsWith(value + 'T');
const validSlot = value => typeof value === 'string' && value.length === 16 && value[10] === 'T' && validDate(value.slice(0, 10)) && validTime(value.slice(11));
const own = (object, key) => Object.hasOwn(object, key);
const SAFE_REASON = Symbol('safe_reason');
const plain = value => value && typeof value === 'object' && !Array.isArray(value);
const exact = (object, keys) => plain(object) && Object.keys(object).every(key => keys.includes(key)) && keys.every(key => own(object, key));
const throwCode = reason => { throw Object.assign(new Error(reason), { reason, [SAFE_REASON]: true }); };
function validAdmissions(admissions) {
  if (!plain(admissions)) return false;
  const entries = Object.keys(admissions).sort();
  return entries.every((time, i) => validTime(time) && validTime(admissions[time]) && (!i || admissions[entries[i - 1]] < admissions[time]));
}
const validWeekdays = days => Array.isArray(days) && days.length >= 1 && days.length < 7 &&
  days.every((day, i) => Number.isSafeInteger(day) && day >= 1 && day <= 7 && (!i || days[i - 1] < day));
const DATE_EXCLUSIONS = new Set(['weekday']);
const MAX_VACATIONS = 24, MAX_VACATION_DAYS = 366, MAX_CAP = 48;
const dayNumber = date => Date.parse(date) / 86400000;
// Inclusive local-date ranges, sorted by start and not overlapping.
const validVacations = list => Array.isArray(list) && list.length <= MAX_VACATIONS && list.every((range, i) =>
  exact(range, ['start', 'end']) && validDate(range.start) && validDate(range.end) && range.start <= range.end &&
  dayNumber(range.end) - dayNumber(range.start) < MAX_VACATION_DAYS && (!i || list[i - 1].end < range.start));
const validAccountList = list => Array.isArray(list) && list.length <= 1000 &&
  list.every((id, i) => typeof id === 'string' && /^[A-Za-z0-9_-]{1,100}$/.test(id) && (!i || list[i - 1] < id));
const validCap = count => Number.isSafeInteger(count) && count >= 1 && count <= MAX_CAP;

function validScheduleEdits(edits) {
  const optional = ['weekdays', 'todayExclusion'].filter(key => own(edits ?? {}, key));
  return exact(edits, ['date', 'times', 'admissions', ...optional]) && validDate(edits.date) && Array.isArray(edits.times) &&
    edits.times.every((time, i) => validTime(time) && (!i || edits.times[i - 1] < time)) && validAdmissions(edits.admissions) &&
    (!own(edits, 'weekdays') || validWeekdays(edits.weekdays)) &&
    (!own(edits, 'todayExclusion') || (DATE_EXCLUSIONS.has(edits.todayExclusion) && !Object.keys(edits.admissions).length));
}
const formatters = new Map();
function localFormatter(zone) {
  if (!formatters.has(zone)) formatters.set(zone, new Intl.DateTimeFormat('en-CA', { timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }));
  return formatters.get(zone);
}
const isZoneName = zone => typeof zone === 'string' && /^[A-Za-z][A-Za-z0-9_+/-]{0,99}$/.test(zone);
function isZone(zone) {
  if (!isZoneName(zone)) return false;
  try { localFormatter(zone); return true; }
  catch { return false; }
}
function validateState(state, marker) {
  const fields = ['schemaVersion', 'installationId', 'scheduleEnabled', 'removalPending', 'configDigest', 'compatibilityDigest', 'pilots', 'cooldowns', 'blocks', 'slots', 'reservations', 'highWater', 'lastWall', 'lastTick', 'activeBatch', 'lastSlotOutcome', 'history', 'skipThrough'];
  if (own(state ?? {}, 'schedulePause')) {
    fields.push('schedulePause');
    const pause = state.schedulePause;
    if (!exact(pause, ['at', 'zone', 'revision']) || !Number.isFinite(pause.at) || !isZone(pause.zone) || !Number.isSafeInteger(pause.revision) || pause.revision < 0) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'lastManual')) {
    fields.push('lastManual');
    const manual = state.lastManual;
    if (!exact(manual, ['startedAt', 'endedAt', 'zone']) || !Number.isFinite(manual.startedAt) || !Number.isFinite(manual.endedAt) || manual.endedAt < manual.startedAt || !isZoneName(manual.zone)) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'zoneChange')) {
    fields.push('zoneChange');
    if (!exact(state.zoneChange, ['at', 'previousZone', 'zone']) || !Number.isFinite(state.zoneChange.at) || !isZoneName(state.zoneChange.previousZone) || !isZoneName(state.zoneChange.zone)) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'lastTickZone')) {
    fields.push('lastTickZone');
    if (!isZone(state.lastTickZone)) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'compatibilityBlockedSince')) {
    fields.push('compatibilityBlockedSince');
    if (!Number.isFinite(state.compatibilityBlockedSince)) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'slotLedger')) {
    fields.push('slotLedger');
    if (!plain(state.slotLedger) || Object.entries(state.slotLedger).some(([slot, row]) =>
      !validSlot(slot) || !exact(row, ['admission', 'verdict', 'cause', 'zone', 'at', 'evidence']) || !validTime(row.admission) || row.verdict !== 'not_admitted' ||
      !LEDGER_CAUSES.has(row.cause) || !isZoneName(row.zone) || !Number.isFinite(row.at) ||
      !exact(row.evidence, row.cause === 'manual_run_overlap' ? ['previousTick', 'tick', 'previousZone', 'manualStartedAt', 'manualEndedAt'] : ['previousTick', 'tick', 'previousZone', ...(own(row.evidence ?? {}, 'pauseStartedAt') ? ['pauseStartedAt'] : [])]) ||
      (own(row.evidence, 'pauseStartedAt') && (row.cause !== 'schedule_disabled' || !Number.isFinite(row.evidence.pauseStartedAt) || row.evidence.pauseStartedAt > row.evidence.tick)) ||
      (row.cause === 'manual_run_overlap' && (!Number.isFinite(row.evidence.manualStartedAt) || !Number.isFinite(row.evidence.manualEndedAt) || row.evidence.manualEndedAt < row.evidence.manualStartedAt)) ||
      !(row.evidence.previousTick === null || Number.isFinite(row.evidence.previousTick)) ||
      !Number.isFinite(row.evidence.tick) || !(row.evidence.previousZone === null || isZoneName(row.evidence.previousZone)))) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'scheduleRevision')) {
    fields.push('scheduleRevision');
    if (!Number.isSafeInteger(state.scheduleRevision) || state.scheduleRevision < 0) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'scheduleEdits')) {
    fields.push('scheduleEdits');
    if (!validScheduleEdits(state.scheduleEdits)) throwCode('invalid_state');
  }
  // Increment B (engine 1.2): each key is stored only when it differs from the default.
  if (own(state ?? {}, 'vacations')) {
    fields.push('vacations');
    if (!validVacations(state.vacations) || !state.vacations.length) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'scheduledAccounts')) {
    fields.push('scheduledAccounts');
    if (!validAccountList(state.scheduledAccounts)) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'caps')) {
    fields.push('caps');
    if (!plain(state.caps) || !Object.keys(state.caps).length || Object.entries(state.caps).some(([id, count]) => !/^[A-Za-z0-9_-]{1,100}$/.test(id) || !validCap(count))) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'settledAt')) {
    fields.push('settledAt');
    if (!Number.isFinite(state.settledAt)) throwCode('invalid_state');
  }
  if (own(state ?? {}, 'scheduleUndo')) {
    fields.push('scheduleUndo');
    const undo = state.scheduleUndo;
    if (!exact(undo, ['revision', 'date', 'previous']) || !Number.isSafeInteger(undo.revision) || undo.revision < 1 || !validDate(undo.date) ||
      !(undo.previous === null || validScheduleEdits(undo.previous))) throwCode('invalid_state');
  }
  if (!exact(state, fields) || state.schemaVersion !== 1 || state.installationId !== marker.installationId || typeof state.scheduleEnabled !== 'boolean' || typeof state.removalPending !== 'boolean' || !/^[a-f0-9]{64}$/.test(state.configDigest) || !/^[a-f0-9]{64}$/.test(state.compatibilityDigest) || !plain(state.pilots) || !plain(state.cooldowns) || !plain(state.blocks) || !plain(state.slots) || !plain(state.reservations) || !Array.isArray(state.history) || state.history.length > 100000 || !(state.highWater === null || typeof state.highWater === 'string') || !(state.lastWall === null || Number.isFinite(state.lastWall)) || !(state.lastTick === null || Number.isFinite(state.lastTick)) || !(state.activeBatch === null || plain(state.activeBatch)) || !(state.lastSlotOutcome === null || plain(state.lastSlotOutcome)) || !(state.skipThrough === null || typeof state.skipThrough === 'string')) throwCode('invalid_state');
  if (state.highWater !== null && !validSlot(state.highWater) || state.skipThrough !== null && !validSlot(state.skipThrough) || Object.keys(state.slots).some(key => !validSlot(key) || !plain(state.slots[key]) || !Array.isArray(state.slots[key].enrollmentIds) || !Number.isFinite(state.slots[key].claimedAt) || (own(state.slots[key], 'admission') && !validTime(state.slots[key].admission)) || (own(state.slots[key], 'outcome') && !/^[a-z_]{1,64}$/.test(state.slots[key].outcome)) || (own(state.slots[key], 'finishedAt') && !Number.isFinite(state.slots[key].finishedAt))) || Object.entries(state.cooldowns).some(([, at]) => !Number.isFinite(at)) || Object.values(state.blocks).some(value => typeof value !== 'string') || Object.values(state.pilots).some(value => !plain(value) || !Number.isFinite(value.at)) || Object.values(state.reservations).some(value => !plain(value) || typeof value.enrollmentId !== 'string' || !exact(value.identity, ['accountId', 'userId']) || !Number.isFinite(value.at) || value.possibleSend !== true || (own(value, 'reservationId') && !validReservationId(value.reservationId)) || (own(value, 'resolved') && (value.resolved !== true || !validReservationId(value.reservationId)))) || state.activeBatch && (!validSlot(state.activeBatch.slot) || !Array.isArray(state.activeBatch.enrollmentIds)) || state.lastSlotOutcome && (!validSlot(state.lastSlotOutcome.slot) || !Number.isFinite(state.lastSlotOutcome.at))) throwCode('invalid_state');
  if (Object.keys(state.slots).length && (state.highWater === null || Object.keys(state.slots).some(slot => slot > state.highWater))) throwCode('invalid_state');
}
// ---- End of the 1.2.6 copy.

const repo = process.env.WARMUP_REPO;
const INSTALLATION = 'install_engine_130';
const OK = { outcome: 'success', reason: 'marker_confirmed', dispatched: true };
const net = code => ({ outcome: 'blocked', reason: 'transport_before_send', dispatched: false, transportCode: code });
const at = iso => Date.parse(iso);
const SLOT = '2026-11-12T08:00';  // 06:00Z in Asia/Gaza
const RETRY_AT = at('2026-11-12T06:10:00Z');

async function prepared({ count = 1, start = at('2026-11-12T06:00:00Z'), zone = 'Asia/Gaza', before } = {}) {
  const clock = fakeClock(start);
  clock.zone = () => zone;
  const f = makeFixture({ clock });
  const paths = { sourceRoot: f.routerRoot, stateRoot: f.routerRoot, codexHome: f.routerRoot,
    poolPath: path.join(f.routerRoot, 'pool.json'), homesDir: f.routerRoot,
    switchPath: path.join(f.routerRoot, 'switch.json'), discoveryPath: path.join(f.routerRoot, 'discovery.json') };
  const put = (file, value) => fs.writeFileSync(file, JSON.stringify(value), { mode: 0o600 });
  put(f.markerPath, { schemaVersion: 1, installationId: INSTALLATION, phase: 'uninitialized', paths, plistPath: f.plistPath });
  put(path.join(f.companionRoot, 'compatibility.json'), { schemaVersion: 1, reviewedRevision: 'a'.repeat(40),
    sourceDigests: Object.fromEntries(Array.from({ length: 13 }, (_, n) => [`src/f-${n}.mjs`, createHash('sha256').update(String(n)).digest('hex')])),
    adapterVersion: 1, requestContractVersion: 1, sourcePathContract: 'synthetic', reviewEvidence: 'synthetic', semantics: 'equivalent' });
  f.services.reader = {
    readRegistry: () => ({ kind: 'ready', coordination: 'idle', accounts: Array.from({ length: count }, (_, n) => ({ routerAccountId: `router_${n}`, eligible: true })) }),
    discoverIdentity: (_ctx, id) => ({ kind: 'ready', identity: { accountId: `workspace-${id}`, userId: `user-${id}` } }),
    checkCompatibility: () => ({ kind: 'ready' }),
    readCredential: (_ctx, e) => ({ kind: 'ready', identity: e.identity, accessToken: 'synthetic', expiresAt: 4102444800000, snapshot: {} }),
    revalidate: () => ({ kind: 'ready' }),
  };
  const calls = [];
  let answer = () => OK;
  f.services.probe = async args => { calls.push(args.credential.identity.accountId); return answer(args.credential.identity.accountId); };
  f.services.context = { root: f.companionRoot, nodePath: '/opt/homebrew/opt/node@22/bin/node', scriptPath: path.join(repo, 'warmup.mjs') };
  const call = command => runCommand(command, f.services.context, f.services);
  const cli = async argv => (await execute(argv, f.services)).json;
  const state = () => JSON.parse(fs.readFileSync(f.statePath, 'utf8'));
  const writeState = value => fs.writeFileSync(f.statePath, JSON.stringify(value), { mode: 0o600 });
  const marker = () => JSON.parse(fs.readFileSync(f.markerPath, 'utf8'));
  assert.equal((await call({ name: 'setup' })).exitCode, 0);
  assert.equal((await call({ name: 'run' })).exitCode, 0);
  if (before) await before(cli);
  assert.equal((await call({ name: 'schedule', action: 'enable' })).exitCode, 0);
  calls.length = 0;
  return { f, clock, call, cli, state, writeState, marker, calls, answer: fn => { answer = fn; }, cleanup: () => f.cleanup() };
}
const retriesOf = s => Object.entries(s.slots).filter(([, claim]) => claim.retry).map(([slot, claim]) => ({ slot, ...claim.retry }));

test('1.3.0: the engine version is 1.3.0-offline', () => {
  assert.equal(engineVersion, '1.3.0-offline');
});

// ---- Item 1: history returns usage.
const USAGE = { primary: { usedPercent: 42, windowMinutes: 300, resetsAt: 1763000000 }, secondary: { usedPercent: 7, windowMinutes: 10080, resetsAt: 1763500000 } };

test('1.3.0 (1): history returns a dispatched scheduled row\'s usage with observedAt, and the history_usage feature', async () => {
  const t = await prepared();
  try {
    t.answer(() => ({ ...OK, usage: USAGE }));
    assert.equal((await t.call({ name: 'tick' })).outcome, 'success');
    const row = (await t.cli(['history'])).rows.find(entry => entry.mode === 'scheduled');
    assert.deepEqual(row.usage, { ...USAGE, observedAt: row.at });
    assert.ok((await t.cli(['status'])).capability.features.includes('history_usage'));
  } finally { t.cleanup(); }
});

test('1.3.0 (1): malformed usage (extra window, out-of-range number, missing observedAt) and skipped rows return none', async () => {
  const t = await prepared();
  try {
    t.answer(() => ({ ...OK, usage: USAGE }));
    assert.equal((await t.call({ name: 'tick' })).outcome, 'success');
    const s = t.state();
    const good = s.history.find(entry => entry.mode === 'scheduled');
    const variants = [
      { ...good.usage, tertiary: { usedPercent: 1 } },
      { ...good.usage, primary: { ...USAGE.primary, usedPercent: 150 } },
      { primary: { usedPercent: 150, windowMinutes: 300 }, observedAt: good.at },
      { primary: USAGE.primary, secondary: USAGE.secondary },
      { ...good.usage, observedAt: 'yesterday' },
    ];
    variants.forEach((usage, n) => s.history.push({ ...good, at: good.at + 1000 * (n + 1), usage }));
    s.history.push({ enrollmentId: good.enrollmentId, outcome: 'blocked', reason: 'cooldown', skipped: true, dispatched: false, mode: 'scheduled', zone: 'Asia/Gaza', model: good.model, at: good.at + 9000, usage: good.usage });
    t.writeState(s);
    const rows = (await t.cli(['history'])).rows;
    assert.equal(rows.length, 1 + 1 + variants.length + 1);
    for (const row of rows.filter(entry => entry.at > good.at)) assert.equal(Object.hasOwn(row, 'usage'), false, JSON.stringify(row));
    assert.deepEqual(rows.find(entry => entry.at === good.at && entry.mode === 'scheduled').usage, good.usage);
  } finally { t.cleanup(); }
});

// ---- Item 2: a dead work lock does not block a tick.
const deadOwner = { pid: 1862, startId: 'Sat Nov 21 11:20:01 2026', installationId: INSTALLATION, nonce: 'dead-owner' };
function plantWorkLock(f) {
  const dir = path.join(f.companionRoot, 'work.lock');
  fs.mkdirSync(dir, { mode: 0o700 });
  fs.writeFileSync(path.join(dir, 'owner.json'), JSON.stringify(deadOwner), { mode: 0o600 });
  return dir;
}

test('1.3.0 (2): tick recovers a work lock whose owner is dead and exits 0; a live owner still gives lock_busy', async () => {
  const t = await prepared({ start: at('2026-11-12T07:00:00Z') });
  try {
    const dir = plantWorkLock(t.f);
    t.f.services.processes.inspect = owner => owner.pid === deadOwner.pid ? 'dead' : 'alive';
    const out = await t.call({ name: 'tick' });
    assert.deepEqual([out.exitCode, out.reason], [0, 'outside_admission_minute']);
    assert.equal(fs.existsSync(dir), false);
    plantWorkLock(t.f);
    t.f.services.processes.inspect = () => 'alive';
    const busy = await t.call({ name: 'tick' });
    assert.deepEqual([busy.exitCode, busy.reason], [3, 'lock_busy']);
  } finally { t.cleanup(); }
});

// ---- Item 3: status.next.occurrence in a fall-back hour.
test('1.3.0 (3): status.next names the occurrence of a repeated fall-back minute and omits it otherwise', async () => {
  // 2026-11-01 00:00 EDT; 01:30 happens at 05:30Z (EDT) and again at 06:30Z (EST).
  const t = await prepared({ start: at('2026-11-01T04:00:00Z'), zone: 'America/New_York', before: async cli => {
    assert.equal((await cli(['schedule', 'add', '01:30', '--today'])).outcome, 'ready');
  } });
  try {
    let next = (await t.cli(['status'])).next;
    assert.deepEqual(next, { slot: '2026-11-01T01:30', admission: '01:30', date: '2026-11-01', at: at('2026-11-01T05:30:00Z'), occurrence: 1 });
    t.clock.setWall(at('2026-11-01T05:31:00Z'));
    next = (await t.cli(['status'])).next;
    assert.deepEqual(next, { slot: '2026-11-01T01:30', admission: '01:30', date: '2026-11-01', at: at('2026-11-01T06:30:00Z'), occurrence: 2 });
    t.clock.setWall(at('2026-11-01T06:31:00Z'));
    next = (await t.cli(['status'])).next;
    assert.equal(next.slot, '2026-11-01T08:00');
    assert.equal(Object.hasOwn(next, 'occurrence'), false);
  } finally { t.cleanup(); }
});

// ---- Item 4: the overlap override is scoped to one admission instant.
test('1.3.0 (4): run --allow-slot-overlap --overlap-at accepts only the refused admission instant', async () => {
  const t = await prepared({ start: at('2026-11-12T05:59:20Z') });
  try {
    assert.ok((await t.cli(['status'])).capability.features.includes('scoped_slot_overlap'));
    const refused = await t.cli(['run']);
    assert.equal(refused.reason, 'slot_overlap_risk');
    assert.equal(refused.overlap.at, at('2026-11-12T06:00:00Z'));
    const other = await t.cli(['run', '--allow-slot-overlap', '--overlap-at', String(at('2026-11-12T11:00:00Z'))]);
    assert.equal(other.reason, 'slot_overlap_risk');
    assert.equal(t.calls.length, 0);
    const scoped = await t.cli(['run', '--allow-slot-overlap', '--overlap-at', String(refused.overlap.at)]);
    assert.equal(scoped.reason, 'run_complete');
    assert.equal(t.calls.length, 1);
  } finally { t.cleanup(); }
});

// ---- Item 8: history --limit N.
test('1.3.0 (8): history --limit accepts 1 and 500, keeps 50 by default and rejects others with bad_limit', async () => {
  const t = await prepared({ start: at('2026-11-12T07:00:00Z') });
  try {
    const s = t.state();
    const base = s.history[0];
    for (let n = 1; n <= 520; n++) s.history.push({ ...base, at: base.at - n * 60000, reservationId: undefined });
    t.writeState(s);
    const total = t.state().history.length;
    assert.ok(total > 500);
    const byDefault = await t.cli(["history"]);
    assert.deepEqual([byDefault.rows.length, byDefault.truncated], [50, true]);
    const one = await t.cli(['history', '--limit', '1']);
    assert.deepEqual([one.outcome, one.rows.length, one.truncated], ['ready', 1, true]);
    assert.equal(one.rows[0].at, base.at);
    const most = await t.cli(['history', '--limit', '500', '--account', base.enrollmentId]);
    assert.deepEqual([most.outcome, most.rows.length, most.truncated], ['ready', 500, true]);
    for (const value of ['0', '501', '07', 'abc', '-1', '1000']) {
      const out = await execute(['history', '--limit', value], t.f.services);
      assert.deepEqual([out.exitCode, out.json.outcome, out.json.reason], [2, 'blocked', 'bad_limit'], value);
    }
    assert.equal((await t.cli(['history', '--limit'])).reason, 'invalid_invocation');
    assert.equal((await t.cli(['history', '--limit', '5', '--limit', '6'])).reason, 'invalid_invocation');
  } finally { t.cleanup(); }
});

// ---- Item 9: lastSlotOutcome.admission.
test('1.3.0 (9): a --today moved slot that ran yesterday reports its admission today', async () => {
  const t = await prepared({ start: at('2026-11-12T04:00:00Z'), before: async cli => {
    assert.equal((await cli(['schedule', 'move', '13:00', '13:30', '--today'])).outcome, 'ready');
  } });
  try {
    t.clock.setWall(at('2026-11-12T11:30:05Z'));
    const out = await t.call({ name: 'tick' });
    assert.equal(out.outcome, 'success');
    assert.equal(t.state().slots['2026-11-12T13:00'].admission, '13:30');
    t.clock.setWall(at('2026-11-13T07:00:00Z'));
    const status = await t.cli(['status']);
    assert.equal(status.lastSlotOutcome.slot, '2026-11-12T13:00');
    assert.equal(status.lastSlotOutcome.admission, '13:30');
    assert.ok(status.capability.features.includes('outcome_admission'));
    const explanation = (await t.cli(['schedule', 'inspect', '--slot', '2026-11-12T13:00'])).explanation;
    assert.equal(explanation.claim.admission, '13:30');
  } finally { t.cleanup(); }
});

// ---- Item 10: one later retry after a network failure before sending.
test('1.3.0 (10): all accounts fail with ENOTFOUND, a retry is booked at +10 min and its tick confirms the slot', async () => {
  const t = await prepared({ count: 2 });
  try {
    t.answer(() => net('ENOTFOUND'));
    const first = await t.call({ name: 'tick' });
    assert.equal(first.outcome, 'partial');
    const ids = t.state().slots[SLOT].enrollmentIds;
    assert.deepEqual(t.state().slots[SLOT].retry, { at: RETRY_AT, enrollmentIds: ids, state: 'pending' });
    assert.deepEqual((await t.cli(['status'])).retryPending, { slot: SLOT, at: RETRY_AT });
    t.clock.setWall(RETRY_AT - 60000);
    assert.equal((await t.call({ name: 'tick' })).reason, 'outside_admission_minute');
    assert.equal(t.state().slots[SLOT].retry.state, 'pending');
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT + 5000);
    const retried = await t.call({ name: 'tick' });
    assert.deepEqual([retried.exitCode, retried.outcome, retried.retry], [0, 'success', true]);
    assert.equal(t.calls.length, 2);
    const s = t.state();
    assert.equal(s.slots[SLOT].retry.state, 'ran');
    assert.equal(s.slots[SLOT].retry.outcome, 'success');
    assert.equal(s.slots[SLOT].outcome, 'success');
    assert.equal(s.lastSlotOutcome.outcome, 'success');
    assert.equal(s.history.filter(row => row.slot === SLOT && row.retry === true).length, 2);
    const history = (await t.cli(['history'])).rows.filter(row => row.slot === SLOT);
    assert.deepEqual(history.map(row => [row.status, row.retry === true]).sort(), [['failed', false], ['failed', false], ['success', true], ['success', true]]);
    const explanation = (await t.cli(['schedule', 'inspect', '--slot', SLOT])).explanation;
    assert.deepEqual(explanation.accounts.map(row => [row.dispatch, row.response]), [['confirmed', 'confirmed'], ['confirmed', 'confirmed']]);
    assert.deepEqual(explanation.retry, { at: RETRY_AT, state: 'ran', outcome: 'success' });
    assert.equal((await t.cli(['status'])).retryPending, null);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): when one account fails and one confirms, the retry covers only the failed one', async () => {
  const t = await prepared({ count: 2 });
  try {
    t.answer(account => account === 'workspace-router_0' ? net('EAI_AGAIN') : OK);
    await t.call({ name: 'tick' });
    const s = t.state();
    const failed = s.history.find(row => row.slot === SLOT && row.reason === 'transport_before_send').enrollmentId;
    assert.deepEqual(s.slots[SLOT].retry.enrollmentIds, [failed]);
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    const retried = await t.call({ name: 'tick' });
    assert.equal(retried.outcome, 'success');
    assert.deepEqual(t.calls, ['workspace-router_0']);
    const last = t.state().lastSlotOutcome;
    assert.equal(last.outcome, 'success');
    assert.equal(last.results.length, 2);
    assert.ok(last.results.every(row => row.outcome === 'success'));
  } finally { t.cleanup(); }
});

test('1.3.0 (10): no retry for a code outside RETRY_CODES, a dispatched failure or an uncertain outcome', async () => {
  for (const answer of [net('ETIMEDOUT'), { ...net('ENOTFOUND'), dispatched: true },
    { outcome: 'uncertain', reason: 'stream_or_transport_uncertain', dispatched: true }]) {
    const t = await prepared();
    try {
      t.answer(() => answer);
      await t.call({ name: 'tick' });
      assert.ok(t.state().slots[SLOT], JSON.stringify(answer));
      assert.deepEqual(retriesOf(t.state()), [], JSON.stringify(answer));
      assert.equal((await t.cli(['status'])).retryPending, null);
    } finally { t.cleanup(); }
  }
});

test('1.3.0 (10): pausing before the retry drops it with a reason', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.clock.setWall(RETRY_AT - 5 * 60000);
    assert.equal((await t.call({ name: 'schedule', action: 'disable' })).exitCode, 0);
    const dropped = t.state().slots[SLOT].retry;
    assert.deepEqual([dropped.state, dropped.reason], ['dropped', 'retry_gate_schedule_disabled']);
    assert.equal((await t.call({ name: 'schedule', action: 'enable' })).exitCode, 0);
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    assert.equal(t.state().slots[SLOT].retry.state, 'dropped');
    const explanation = (await t.cli(['schedule', 'inspect', '--slot', SLOT])).explanation;
    assert.deepEqual(explanation.retry, { at: RETRY_AT, state: 'dropped', dropped: 'retry_gate_schedule_disabled' });
  } finally { t.cleanup(); }
});

test('1.3.0 (10): compatibility blocked at the retry tick drops it with a reason', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.f.services.reader.checkCompatibility = () => ({ kind: 'blocked' });
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    assert.equal((await t.call({ name: 'tick' })).reason, 'compatibility_blocked');
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_compatibility_blocked']);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): no tick until +21 min drops the retry as retry_window_passed', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT + 21 * 60000);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_window_passed']);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): a retry that would break spacing to the next admission is dropped', async () => {
  const t = await prepared({ start: at('2026-11-12T05:50:00Z'), before: async cli => {
    assert.equal((await cli(['schedule', 'add', '08:20', '--today'])).outcome, 'ready');
  } });
  try {
    t.answer(() => net('ENOTFOUND'));
    t.clock.setWall(at('2026-11-12T06:00:00Z'));
    await t.call({ name: 'tick' });
    assert.equal(t.state().slots[SLOT].retry.state, 'pending');
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_schedule_spacing']);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): a retry batch that fails with ENOTFOUND again books no second retry', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.clock.setWall(RETRY_AT);
    const retried = await t.call({ name: 'tick' });
    assert.equal(retried.retry, true);
    let s = t.state();
    assert.deepEqual([s.slots[SLOT].retry.state, s.slots[SLOT].retry.outcome], ['ran', 'partial']);
    assert.deepEqual(retriesOf(s).filter(retry => retry.state === 'pending'), []);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT + 60000);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    s = t.state();
    assert.equal(s.history.filter(row => row.slot === SLOT).length, 2);
    assert.equal((await t.cli(['status'])).retryPending, null);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): a manual run never books a retry', async () => {
  const t = await prepared({ start: at('2026-11-12T07:00:00Z') });
  try {
    t.answer(() => net('ENOTFOUND'));
    const out = await t.call({ name: 'run' });
    assert.equal(out.results[0].reason, 'transport_before_send');
    assert.deepEqual(retriesOf(t.state()), []);
    assert.equal((await t.cli(['status'])).retryPending, null);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): state with a pending, a ran and a dropped retry loads under the 1.2.6 validator', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    assert.equal(t.state().slots[SLOT].retry.state, 'pending');
    validateState(t.state(), t.marker());
    t.answer(() => OK);
    t.clock.setWall(RETRY_AT);
    assert.equal((await t.call({ name: 'tick' })).retry, true);
    assert.equal(t.state().slots[SLOT].retry.state, 'ran');
    validateState(t.state(), t.marker());
    t.answer(() => net('ENOTFOUND'));
    t.clock.setWall(at('2026-11-12T11:00:00Z'));  // 13:00 Gaza
    await t.call({ name: 'tick' });
    assert.equal(t.state().slots['2026-11-12T13:00'].retry.state, 'pending');
    validateState(t.state(), t.marker());
    t.clock.setWall(at('2026-11-12T11:40:00Z'));
    await t.call({ name: 'tick' });
    const s = t.state();
    assert.deepEqual(retriesOf(s).map(retry => [retry.slot, retry.state]), [[SLOT, 'ran'], ['2026-11-12T13:00', 'dropped']]);
    assert.ok(s.history.some(row => row.retry === true));
    validateState(s, t.marker());
    // The copied validator is the strict one: a new top-level field or a new ledger cause fails it.
    assert.throws(() => validateState({ ...s, retryPending: { slot: SLOT, at: RETRY_AT } }, t.marker()), { reason: 'invalid_state' });
    const ledgerRow = { admission: '08:00', verdict: 'not_admitted', cause: 'retry_window_passed', zone: 'Asia/Gaza', at: RETRY_AT, evidence: { previousTick: null, tick: RETRY_AT, previousZone: null } };
    assert.throws(() => validateState({ ...s, slotLedger: { '2026-11-12T18:00': ledgerRow } }, t.marker()), { reason: 'invalid_state' });
    validateState({ ...s, slotLedger: { '2026-11-12T18:00': { ...ledgerRow, cause: 'no_tick_between' } } }, t.marker());
    // And a 1.2.6 state without any retry field loads under 1.3.0.
    for (const claim of Object.values(s.slots)) delete claim.retry;
    for (const row of s.history) delete row.retry;
    t.writeState(s);
    assert.equal((await t.cli(['status'])).outcome, 'ready');
  } finally { t.cleanup(); }
});

test('1.3.0 (10): with a daily cap of 1 the retry still sends, under the same reservation', async () => {
  const t = await prepared();
  try {
    const id = JSON.parse(fs.readFileSync(t.f.configPath, 'utf8')).enrollments[0].enrollmentId;
    assert.equal((await t.call({ name: 'schedule', action: 'cap', account: id, count: 1 })).exitCode, 0);
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    const before = Object.entries(t.state().reservations).filter(([key]) => !key.startsWith('manual:'));
    assert.equal(before.length, 1);
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    assert.equal((await t.call({ name: 'tick' })).outcome, 'success');
    assert.equal(t.calls.length, 1);
    const after = Object.entries(t.state().reservations).filter(([key]) => !key.startsWith('manual:'));
    assert.deepEqual(after.map(([key]) => key), before.map(([key]) => key));
    assert.notEqual(after[0][1].reservationId, before[0][1].reservationId);
    assert.equal(after[0][1].resolved, true);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): A confirms, B fails with ENOTFOUND and its retry fails again: the slot stays partial and blockedSlots is unchanged', async () => {
  const t = await prepared({ count: 2 });
  try {
    t.answer(account => account === 'workspace-router_0' ? net('ENOTFOUND') : OK);
    assert.equal((await t.call({ name: 'tick' })).outcome, 'partial');
    assert.equal(t.state().slots[SLOT].outcome, 'partial');
    const blockedBefore = (await t.cli(['status'])).blockedSlots;
    t.answer(() => net('ENOTFOUND'));
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    assert.equal((await t.call({ name: 'tick' })).retry, true);
    assert.deepEqual(t.calls, ['workspace-router_0']);
    const s = t.state();
    assert.equal(s.slots[SLOT].retry.state, 'ran');
    assert.equal(s.slots[SLOT].outcome, 'partial');
    assert.equal(s.lastSlotOutcome.outcome, 'partial');
    assert.deepEqual(s.lastSlotOutcome.results.map(row => row.outcome).sort(), ['blocked', 'success']);
    assert.deepEqual((await t.cli(['status'])).blockedSlots, blockedBefore);
  } finally { t.cleanup(); }
});

// A later claim cannot happen through ticks before the retry is due (spacing is at least 15 min and the
// retry is due at +10 min), so the later claim is seeded into the state the engine wrote.
test('1.3.0 (10): a later slot claimed before the retry runs drops it as retry_superseded', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    const s = t.state();
    const later = '2026-11-12T13:00';
    s.slots[later] = { enrollmentIds: [...s.slots[SLOT].enrollmentIds], claimedAt: RETRY_AT - 60000, zone: 'Asia/Gaza', admission: '13:00', outcome: 'success', finishedAt: RETRY_AT - 60000 };
    s.highWater = later;
    t.writeState(s);
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_superseded']);
    assert.equal((await t.cli(['status'])).retryPending, null);
  } finally { t.cleanup(); }
});

// ---- Review round: manual runs since the failure, pause during a retry, interruption, accounts and zone.
const idOf = (t, n) => JSON.parse(fs.readFileSync(t.f.configPath, 'utf8')).enrollments.find(e => e.routerAccountId === `router_${n}`).enrollmentId;

test('1.3.0 (10): a manual run that confirms both accounts before +10 min stops the retry (retry_gate_manual_since)', async () => {
  const t = await prepared({ count: 2 });
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.answer(() => OK);
    t.clock.setWall(RETRY_AT - 5 * 60000);
    assert.equal((await t.call({ name: 'run' })).outcome, 'success');
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_manual_since']);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): a manual run that confirms only A leaves the retry to send only B', async () => {
  const t = await prepared({ count: 2 });
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.answer(() => OK);
    t.clock.setWall(RETRY_AT - 5 * 60000);
    assert.equal((await t.call({ name: 'run', account: idOf(t, 0) })).outcome, 'success');
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT);
    assert.equal((await t.call({ name: 'tick' })).retry, true);
    assert.deepEqual(t.calls, ['workspace-router_1']);
    assert.equal(t.state().activeBatch, null);
    assert.equal(t.state().slots[SLOT].retry.state, 'ran');
  } finally { t.cleanup(); }
});

test('1.3.0 (10): a manual run holding the work lock at +10 min blocks that tick; the next tick drops the retry as retry_gate_manual_since', async () => {
  const t = await prepared({ count: 2 });
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.answer(() => OK);
    t.calls.length = 0;
    const dir = plantWorkLock(t.f);
    const inspect = t.f.services.processes.inspect;
    t.f.services.processes.inspect = () => 'alive';
    t.clock.setWall(RETRY_AT);
    const busy = await t.call({ name: 'tick' });
    assert.deepEqual([busy.exitCode, busy.reason], [3, 'lock_busy']);
    assert.equal(t.calls.length, 0);
    assert.equal(t.state().slots[SLOT].retry.state, 'pending');
    // The manual run finishes (its lock goes) having confirmed both accounts.
    fs.rmSync(dir, { recursive: true, force: true });
    t.f.services.processes.inspect = inspect;
    t.clock.setWall(RETRY_AT + 60000);
    assert.equal((await t.call({ name: 'run' })).outcome, 'success');
    t.calls.length = 0;
    t.clock.setWall(RETRY_AT + 2 * 60000);
    await t.call({ name: 'tick' });
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_manual_since']);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): a pause during a running retry batch waits for it instead of being refused at once', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    let pausing = null;
    t.f.services.probe = async () => {
      assert.equal(t.state().activeBatch.startedAt, RETRY_AT);
      t.f.services.processes.inspect = () => 'alive';  // the tick holding the work lock is a live owner
      pausing = t.call({ name: 'schedule', action: 'disable' });
      await new Promise(resolve => setTimeout(resolve, 150));
      return OK;
    };
    t.clock.setWall(RETRY_AT);
    const retried = await t.call({ name: 'tick' });
    assert.deepEqual([retried.outcome, retried.retry], ['success', true], JSON.stringify(retried));
    const paused = await pausing;
    assert.deepEqual([paused.exitCode, paused.reason], [0, 'schedule_disabled']);
    assert.equal(t.state().scheduleEnabled, false);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): an interrupted retry (stored as ran, nothing sent) is not sent by the next tick', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    // What retryBatch stores before it sends; the process then stops.
    const s = t.state();
    s.slots[SLOT].retry = { ...s.slots[SLOT].retry, state: 'ran' };
    s.activeBatch = { slot: SLOT, enrollmentIds: s.slots[SLOT].retry.enrollmentIds, zone: 'Asia/Gaza', retry: true, startedAt: RETRY_AT };
    t.writeState(s);
    t.answer(() => OK);
    t.calls.length = 0;
    for (const offset of [0, 60000, 5 * 60000]) {
      t.clock.setWall(RETRY_AT + offset);
      await t.call({ name: 'tick' });
    }
    assert.equal(t.calls.length, 0);
    assert.equal(t.state().slots[SLOT].retry.state, 'ran');
    assert.equal((await t.cli(['status'])).retryPending, null);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): an account taken out of the schedule is not retried; with none left the retry drops with a reason', async () => {
  for (const removeAll of [false, true]) {
    const t = await prepared({ count: 2 });
    try {
      t.answer(() => net('ENOTFOUND'));
      await t.call({ name: 'tick' });
      t.clock.setWall(RETRY_AT - 5 * 60000);
      const change = removeAll ? ['schedule', 'accounts', '--only'] : ['schedule', 'accounts', '--remove', idOf(t, 0)];
      assert.equal((await t.cli(change)).outcome, 'ready', change.join(' '));
      t.answer(() => OK);
      t.calls.length = 0;
      t.clock.setWall(RETRY_AT);
      await t.call({ name: 'tick' });
      const retry = t.state().slots[SLOT].retry;
      if (removeAll) {
        assert.equal(t.calls.length, 0);
        assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_no_scheduled_accounts']);
      } else {
        assert.deepEqual(t.calls, ['workspace-router_1']);
        assert.equal(retry.state, 'ran');
      }
    } finally { t.cleanup(); }
  }
});

test('1.3.0 (10): a zone change at the retry tick drops it as retry_gate_zone_changed', async () => {
  const t = await prepared();
  try {
    t.answer(() => net('ENOTFOUND'));
    await t.call({ name: 'tick' });
    t.answer(() => OK);
    t.calls.length = 0;
    t.clock.zone = () => 'Europe/Paris';
    t.clock.setWall(RETRY_AT);
    assert.equal((await t.call({ name: 'tick' })).reason, 'zone_changed');
    assert.equal(t.calls.length, 0);
    const retry = t.state().slots[SLOT].retry;
    assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_zone_changed']);
  } finally { t.cleanup(); }
});

test('1.3.0 (10): an unresolved reservation from a manual run after the failure counts as sent (retry_gate_manual_since)', async () => {
  for (const both of [false, true]) {
    const t = await prepared({ count: 2 });
    try {
      t.answer(() => net('ENOTFOUND'));
      await t.call({ name: 'tick' });
      // A manual run stopped after a possible send, before its history row: only its reservation remains.
      const s = t.state();
      const config = JSON.parse(fs.readFileSync(t.f.configPath, 'utf8'));
      const killed = both ? config.enrollments : config.enrollments.filter(e => e.routerAccountId === 'router_0');
      killed.forEach((e, n) => {
        s.reservations[`manual:0000000${n}-0000-4000-8000-000000000000`] = { enrollmentId: e.enrollmentId, identity: e.identity, at: RETRY_AT - 5 * 60000, possibleSend: true, reservationId: `res_0000000${n}-0000-4000-8000-000000000000` };
      });
      t.writeState(s);
      t.answer(() => OK);
      t.calls.length = 0;
      t.clock.setWall(RETRY_AT);
      await t.call({ name: 'tick' });
      const retry = t.state().slots[SLOT].retry;
      if (both) {
        assert.equal(t.calls.length, 0);
        assert.deepEqual([retry.state, retry.reason], ['dropped', 'retry_gate_manual_since']);
      } else {
        assert.deepEqual(t.calls, ['workspace-router_1']);
        assert.equal(retry.state, 'ran');
      }
    } finally { t.cleanup(); }
  }
});

test('1.3.0 (10): a manual run after the failure that is skipped or not dispatched does not stop the retry', async () => {
  for (const manual of [net('ENOTFOUND'), { outcome: 'blocked', reason: 'rate_limited', dispatched: false }, 'skipped']) {
    const t = await prepared();
    try {
      t.answer(() => net('ENOTFOUND'));
      await t.call({ name: 'tick' });
      t.clock.setWall(RETRY_AT - 5 * 60000);
      if (manual === 'skipped') {
        const s = t.state();
        const id = s.slots[SLOT].enrollmentIds[0];
        s.cooldowns[id] = RETRY_AT - 60000;  // the manual run is skipped with `cooldown`; it ends before the retry
        t.writeState(s);
      } else t.answer(() => manual);
      const out = await t.call({ name: 'run' });
      if (manual === 'skipped') assert.equal(out.results[0].reason, 'cooldown');
      else assert.equal(out.results[0].dispatched, false);
      t.answer(() => OK);
      t.calls.length = 0;
      t.clock.setWall(RETRY_AT);
      assert.equal((await t.call({ name: 'tick' })).retry, true, JSON.stringify(manual));
      assert.equal(t.calls.length, 1);
      assert.equal(t.state().slots[SLOT].retry.state, 'ran');
    } finally { t.cleanup(); }
  }
});
