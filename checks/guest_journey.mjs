import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js';

// The harness passes this guest's short-lived grant through stdin.
const { endpoint, accessToken, eventUrl, expectedVenue } = JSON.parse(readFileSync(0, 'utf8'));
const client = new Client({ name: 'mimi-guest-check', version: '1.0' });
const transport = new StreamableHTTPClientTransport(new URL(endpoint), {
  requestInit: { headers: { Authorization: 'Bearer ' + accessToken } }
});
async function call(name, args) {
  const result = await client.callTool({ name, arguments: args });
  assert.equal(result.isError, false, JSON.stringify(result.structuredContent));
  return result.structuredContent;
}
try {
  await client.connect(transport);
  const ref = { event_url: eventUrl };
  const event = await call('get_event', ref);
  assert.equal(event.facts.title, 'Saturday supper');
  assert.ok(expectedVenue, 'The host journey must supply the venue it locked');
  assert.equal(event.facts.venue, expectedVenue, 'The guest should see the venue locked by the host agent');
  const choices = await call('list_interactions', ref);
  const rsvp = choices.interactions.find(action => action.kind === 'rsvp');
  assert.ok(rsvp, 'RSVP should be visible to the invited guest');
  const args = { ...ref, input: { status: 'going' }, interaction_id: rsvp.interaction_id, idempotency_key: randomUUID() };
  const receipt = await call('perform_interaction', args);
  assert.deepEqual(await call('perform_interaction', args), receipt);
  assert.equal((await call('get_event', ref)).my_rsvp.status, 'going');
  const available = await call('list_interactions', ref);
  const shift = available.interactions.find(action => action.kind === 'claim' && action.label === 'Claim Set the table');
  assert.ok(shift, 'The guest should be able to take the shift the host added');
  const claim = { ...ref, interaction_id: shift.interaction_id, input: {}, idempotency_key: randomUUID() };
  const claimed = await call('perform_interaction', claim);
  assert.equal(claimed.outcome, 'claimed');
  assert.deepEqual(await call('perform_interaction', claim), claimed);
  const after = await call('list_interactions', ref);
  assert.ok(!after.interactions.some(action => action.interaction_id === shift.interaction_id));
} finally {
  await client.close();
}
