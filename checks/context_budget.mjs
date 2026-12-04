import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { getEncoding } from 'js-tiktoken';

const flow = JSON.parse(readFileSync(0, 'utf8'));
const encoding = getEncoding('o200k_base');
const count = text => encoding.encode(text).length;
const total = texts => texts.reduce((sum, text) => sum + count(text), 0);
const connection = count(flow.instructions) + count(JSON.stringify(flow.tools));
const returned = total(flow.responses);
const requested = total(flow.requests);
const withWireCopies = total(flow.wire);
console.log(`o200k_base: connection ${connection}, authoring responses ${returned}, client arguments ${requested}, complete tool-result objects ${withWireCopies}.`);
assert.ok(connection <= 2500, 'Mimi discovery exceeded 2,500 tokens');
assert.ok(connection + returned <= 8000, 'Mimi-supplied authoring context exceeded 8,000 tokens');
