// dev/access.mjs reads the access page the walk tools drive. It is held against the page itself
// (`portal.mjs` hostView) in each state a review host passes through.

import test from 'node:test';
import assert from 'node:assert/strict';
import { stateOf } from '../dev/access.mjs';
import { hostView } from '../src/portal.mjs';
import { makeHost, Phone } from './helpers.mjs';

test('the access page is read as unpaired, link, waiting with the six words, finishing and paired', async () => {
	const { host, now } = makeHost();
	const view = async () => stateOf(hostView({ label: 'Apple App Review', username: 'apple-review', status: await host.status(), now: now() }));
	assert.deepEqual(await view(), { state: 'unpaired' });
	const { link, code } = await host.openPairing();
	assert.deepEqual(await view(), { state: 'link', link });
	const phone = new Phone(host);
	assert.equal((await phone.pair(code)).status, 200);
	const waiting = await view();
	assert.equal(waiting.state, 'waiting');
	assert.deepEqual(waiting.words, (await host.status()).words);
	assert.equal(waiting.words.length, 6);
	await host.confirmOnMac(true);
	assert.deepEqual(await view(), { state: 'finishing' }, 'pressed here; the phone has not used the pairing yet');
	assert.equal((await phone.events('thread_id=thr_review_welcome')).status, 200);
	assert.deepEqual(await view(), { state: 'paired' });
	assert.throws(() => stateOf('<html>something else</html>'), /does not know/);
});
