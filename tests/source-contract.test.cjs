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

test('mobile interactive controls keep accessible touch targets and clear disabled states', () => {
  assert.match(html, /input:not\(\[type="checkbox"\]\):not\(\[type="radio"\]\),textarea\{min-height:48px\}/);
  assert.match(html, /\.tabs button,\.seg button,\.chips button,\.stepper button,\.x,details summary\{min-height:48px\}/);
  assert.match(html, /button:disabled\{opacity:\.56;cursor:not-allowed\}/);
});

test('reduced-motion preference is respected', () => {
  assert.match(html, /@media\(prefers-reduced-motion:reduce\)/);
});

test('owner and seller retain distinct home tabs with shared role acceptance', () => {
  assert.match(html, /if\(!\['owner','seller'\]\.includes\(role\)\)/);
  assert.match(html, /if\(role==='owner'\) setTab\('shops'\); else setTab\('day'\);/);
});

test('daily close still requires bread activity and a physical cash count', () => {
  assert.match(html, /if \(c\.n <= 0\)/);
  assert.match(html, /else if \(c\.counted === null\)/);
  assert.match(html, /d\.closed = true; d\.closedAt = Date\.now\(\); commit\(\);/);
});

test('shop deliveries snapshot the configured shop price and payments remain separate records', () => {
  assert.match(html, /const price=Number\(S\.settings\.shopPrice\|\|0\)/);
  assert.match(html, /unit_price_riyal:price/);
  assert.match(html, /amount_riyal:amount/);
});

test('approved direct and shop prices remain 40 and 34 whole rials respectively', () => {
  assert.match(html, /settings:\{price:40, shopPrice:34/);
  assert.match(html, /key==='price'\|\|key==='shopPrice'/);
  assert.match(html, /const price=Number\(S\.settings\.shopPrice\|\|0\)/);
});

test('no inline button style overrides the minimum mobile touch size', () => {
  assert.doesNotMatch(html, /style="[^"]*min-height:(?:[0-3]?\d|4[0-7])px/);
});
