// Trial of the branch rule: this test fails on purpose. Never merge it.
import test from 'node:test';
import assert from 'node:assert/strict';

test('gate trial: must fail', () => assert.equal(1, 2));
