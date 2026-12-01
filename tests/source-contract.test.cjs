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

test('new operating days snapshot the configured direct-sale bread price', () => {
  assert.match(html, /b\.price = Number\(S\.settings\.price\)/);
});

test('all daily bread-value calculations use the day price snapshot', () => {
  assert.match(html, /var dayPrice = Number\(d\.price \|\| s\.price\)/);
  assert.match(html, /var wasteVal = wasteN \* dayPrice/);
  assert.match(html, /var charity = num\(d\.charity\), charityVal = charity \* dayPrice/);
  assert.match(html, /bv = bn \* dayPrice/);
  assert.match(html, /ownerBreadVal = ownerBread \* dayPrice/);
  assert.match(html, /return \{price:dayPrice,/);
});

test('changing the configured direct-sale price freezes legacy day prices before updating settings', () => {
  assert.match(html, /if\(key==='price' && value!==Number\(S\.settings\.price\)\)\{/);
  assert.match(html, /if\(day && \(day\.price===undefined \|\| day\.price===null \|\| day\.price===''\)\) day\.price=previousPrice/);
  assert.match(html, /S\.settings\[key\]=value/);
});

test('daily debt and waste values use the selected day price', () => {
  assert.match(html, /amt:v \* \(D\(\)\.price \|\| S\.settings\.price\)/);
  assert.match(html, /money\(tot \* \(d\.price \|\| S\.settings\.price\)\)/);
  assert.match(html, /money\(v \* \(D\(\)\.price \|\| S\.settings\.price\)\)/);
});

test('price settings explain that snapshots affect only new operating days and deliveries', () => {
  assert.match(html, /يُثبَّت سعر البيع المباشر لكل يوم عند بدء تسجيله/);
  assert.match(html, /يُثبَّت سعر المحل في كل عملية تسليم/);
});
