const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');

test('configured direct and shop bread prices reject fractional or non-positive rials', () => {
  assert.match(html, /\(key==='price'\|\|key==='shopPrice'\)&&\(!Number\.isSafeInteger\(value\)\|\|value<1\)/);
});

test('shop delivery quantity must be a positive integer before insert', () => {
  assert.match(html, /if\(!Number\.isInteger\(qty\)\|\|qty<1\)/);
});

test('shop delivery unit price must be a positive whole rial amount', () => {
  assert.match(html, /if\(!Number\.isSafeInteger\(price\)\|\|price<1\)/);
  assert.match(html, /unit_price_riyal:price/);
});

test('shop payment amount must be a positive whole rial amount', () => {
  assert.match(html, /if\(!Number\.isSafeInteger\(amount\)\|\|amount<1\)/);
  assert.match(html, /amount_riyal:amount/);
});

test('shop balances use persisted delivery totals and payment amounts', () => {
  assert.match(html, /Number\(v\.total_riyal\)/);
  assert.match(html, /Number\(v\.amount_riyal\)/);
});

test('shared state writes use optimistic concurrency versioning', () => {
  assert.match(html, /p_expected_updated_at:cloud\.version/);
  assert.match(html, /save_bakery_app_state/);
});

test('a failed cloud save is not reported as successfully synchronized', () => {
  assert.match(html, /تعذّر الحفظ السحابي/);
  assert.match(html, /if\(error\).*?تعذّر الحفظ السحابي/s);
});
