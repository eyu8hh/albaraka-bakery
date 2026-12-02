const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');



test('sign-out waits for an active cloud flush and refuses to exit while revisions remain unsynchronized', () => {
  const helperStart = html.indexOf('async function flushBeforeSignOut()');
  const helperEnd = html.indexOf('async function signOutNow()', helperStart);
  assert.ok(helperStart >= 0 && helperEnd > helperStart);
  const helper = html.slice(helperStart, helperEnd);
  assert.match(helper, /while\(cloud\.flushing && Date\.now\(\)<deadline\)/);
  assert.match(helper, /while\(cloud\.syncedRevision!==cloud\.revision && Date\.now\(\)<deadline\)/);
  assert.match(helper, /تعذّرت مزامنة آخر التعديلات؛ بقيت مسجّلاً لحماية البيانات/);
  const signOutStart = helperEnd;
  const signOutEnd = html.indexOf("$('#signOut').addEventListener", signOutStart);
  const signOut = html.slice(signOutStart, signOutEnd);
  assert.match(signOut, /if\(cloud\.ok\) await flushBeforeSignOut\(\)/);
  assert.doesNotMatch(signOut, /await flush\(\)/);
});

test('waste reason choices are always rendered as three visible native radio options', () => {
  const wasteCard = html.slice(html.indexOf('<h2>الخبز الملغي</h2>'), html.indexOf('<!-- السحوبات والاستهلاك'));
  assert.match(wasteCard, /name="wasteReason" value="burnt"><span>محروق<\/span>/);
  assert.match(wasteCard, /name="wasteReason" value="dropped"><span>سقط عند الطهي<\/span>/);
  assert.match(wasteCard, /name="wasteReason" value="left"><span>بقي عند الإغلاق<\/span>/);
  assert.match(html, /\.waste-reasons\{display:grid;grid-template-columns:repeat\(3,minmax\(0,1fr\)\)/);
  assert.match(html, /wreason=e\.target\.value/);
  assert.match(html, /wreason=''; \$\('#wReason'\)\.querySelectorAll\('input'\)/);
});

test('configured direct and shop bread prices reject fractional or non-positive rials', () => {
  assert.match(html, /\(key==='price'\|\|key==='shopPrice'\)&&\(!Number\.isSafeInteger\(value\)\|\|value<1\)/);
});

test('dough and cook wages are editable fixed whole-rial rates per produced loaf', () => {
  assert.match(html, /doughPerLoaf:5, cookPerLoaf:5/);
  assert.match(html, /data-k="doughPerLoaf"/);
  assert.match(html, /data-k="cookPerLoaf"/);
  assert.match(html, /أجر العجّان عن كل خبزة/);
  assert.match(html, /أجر الطاهي عن كل خبزة/);
  assert.match(html, /due=nShift\[sk\]\*rate/);
  assert.match(html, /Number\.isSafeInteger\(value\)\|\|value<0/);
  assert.doesNotMatch(html, /nShift\[sk\] \* dayPrice \* \(rk === 'dough' \? s\.dough : s\.cook\) \/ 100/);
});

test('legacy closed days retain their previous effective wage rate and new days snapshot rates at close', () => {
  assert.match(html, /day\.compensationRates=\{dough:dayPrice\*num\(out\.settings\.dough\)\/100,cook:dayPrice\*num\(out\.settings\.cook\)\/100\}/);
  assert.match(html, /if\(!d\.compensationRates\)d\.compensationRates=\{dough:Number\(S\.settings\.doughPerLoaf\),cook:Number\(S\.settings\.cookPerLoaf\)\}/);
  assert.match(html, /doughPerLoaf:source\.settings\.doughPerLoaf,cookPerLoaf:source\.settings\.cookPerLoaf/);
  assert.match(html, /compensationMigrationNeeded&&navigator\.onLine/);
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
  assert.match(html, /Number\(v\.total_riyal(?:\|\|)/);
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

test('morning seller duration controls evening seller visibility and half-day status', () => {
  assert.match(html, /<select id="seller-duration-M" data-seller-duration="M-seller"/);
  assert.match(html, /duration=i\.value==='full'\?'full':i\.value==='half'\?'half':''/);
  assert.match(html, /if\(duration==='half'\) eveningEntry\.duration='half';/);
  assert.match(html, /evening\.hidden=full\|\|duration!=='half'/);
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

test('new operating days snapshot the configured direct-sale bread price', () => {
  assert.match(html, /b\.price = Number\(S\.settings\.price\)/);
});

test('first-day opening cash is 8200 rial and next-day carry is separate from today opening cash', () => {
  assert.match(html, /settings:\{price:40, shopPrice:34, dough:10, cook:10, doughPerLoaf:5, cookPerLoaf:5, compensationModel:"per-loaf-v1", seller:1000, float:8200, openingBalanceInitialized:false\}/);
  assert.match(html, /if \(!S\.settings\.openingBalanceInitialized\)/);
  assert.match(html, /if\(!hasEarlierOperatingDay\)S\.days\[cur\]\.float=8200/);
  assert.match(html, /S\.settings\.openingBalanceInitialized=true;\s*save\(\);/);
  assert.match(html, /openingBalanceInitialized:source\.settings\.openingBalanceInitialized/);
  assert.match(html, /var openingFloat = num\(d\.float !== undefined \? d\.float : s\.float\)/);
  assert.match(html, /var expected = openingFloat \+ net/);
  assert.match(html, /carry:d\.carry/);
  assert.match(html, /b\.float = prev && S\.days\[prev\]\.carry !== undefined && S\.days\[prev\]\.carry !== '' \? num\(S\.days\[prev\]\.carry\)/);
  assert.match(html, /D\(\)\.carry = e\.target\.value/);
  assert.match(html, /المبلغ الذي سيبقى في الخزنة لليوم الموالي/);
  assert.match(html, /لا يغيّر رصيد افتتاح اليوم أو حساباته/);
  assert.match(html, /الرصيد الافتتاحي للخزنة اليوم/);
  assert.match(html, /المبلغ المرحّل إلى الغد/);
  assert.match(html, /حدد المبلغ الذي سيبقى في الخزنة لليوم الموالي/);
});

test('all daily bread-value calculations use the day price snapshot', () => {
  assert.match(html, /var dayPrice = Number\(d\.price \|\| s\.price\)/);
  assert.match(html, /var wasteVal = wasteN \* dayPrice/);
  assert.match(html, /var charity = num\(d\.charity\) \+ charityEntries\.reduce/);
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

test('the visible application identity consistently uses مخبزة الكوثر', () => {
  assert.match(html, /<title>مخبزة الكوثر<\/title>/);
  assert.match(html, /مخبزة الكوثر/);
  assert.doesNotMatch(html, /مخبزة البركة/);
});

test('full cloud backup uses one transactional server snapshot with checksum and complete dataset restore', () => {
  assert.match(html, /id="bShow" class="primary">تنزيل نسخة سحابية كاملة/);
  assert.match(html, /id="backupFile" type="file"/);
  assert.match(html, /id="bLoad" disabled/);
  assert.match(html, /sb\.rpc\('export_bakery_backup'\)/);
  assert.match(html, /sb\.rpc\('restore_bakery_backup',\{p_snapshot:pendingBakeryBackup\}\)/);
  assert.match(html, /source_project_ref/);
  assert.match(html, /SHA-256/);
  assert.match(html, /سيعيد الخادم التحقق/);
  assert.doesNotMatch(html, /readAllRows\('bakery_shops'/);
});
test('restore is owner-only, requires a validated same-project file and warns before full replacement', () => {
  assert.match(html, /cloud\.role!=='owner'/);
  assert.match(html, /function backupSummary\(snapshot\)/);
  assert.match(html, /snapshot\.source_project_ref!=='svbrddhkhoqwztwxlbhj'/);
  assert.match(html, /معاملة واحدة/);
  assert.match(html, /أغلق الموقع على الأجهزة الأخرى/);
  assert.match(html, /استعادة مخبزة الكوثر/);
  assert.match(html, /get_bakery_restore_checkpoint/);
  assert.match(html, /bDownloadCheckpoint/);
  assert.doesNotMatch(html, /S = \{ settings:Object\.assign\([\s\S]*?o\.days/);
});
test('save paths do not call the undefined markDirty helper', () => {
  assert.doesNotMatch(html, /\bmarkDirty\s*\(/);
  assert.match(html, /localStorage\.setItem\(KEY, JSON\.stringify\(S\)\)/);
  assert.match(html, /save_bakery_app_state.*p_payload:sent/s);
});

test('daily edits and settings reach the shared save path while full restore stays explicitly controlled', () => {
  assert.match(html, /function commit\(\)[\s\S]*?save\(\);/);
  assert.match(html, /S\.settings\[key\]=value;\s*save\(\);/);
  assert.doesNotMatch(html, /delete S\.days\[/);
  assert.doesNotMatch(html, /\.delete\(\)/);
  assert.match(html, /id="bLoad" disabled/);
  assert.match(html, /restore_bakery_backup/);
  assert.doesNotMatch(html, /S = \{ settings:Object\.assign\([\s\S]*?o\.days/);
});

test('seller navigation is limited to Today and Debts and seller date navigation is locked to Morocco today', () => {
  assert.match(html, /cloud\.role === 'seller' && !\['day','debts'\]\.includes\(t\)/);
  assert.match(html, /button\.hidden = seller && !\['day','debts'\]\.includes\(button\.dataset\.tab\)/);
  assert.match(html, /\$\('#date'\)\.disabled = seller/);
  assert.match(html, /timeZone:'Africa\/Casablanca'/);
});

test('an explicit Save changes button confirms cloud synchronization before reporting success', () => {
  assert.match(html, /id="saveChanges"/);
  assert.match(html, /await flushBeforeSignOut\(\)/);
  assert.match(html, /تم تأكيد حفظ جميع التغييرات في الحساب المشترك/);
  assert.match(html, /لا يوجد اتصال بالحساب المشترك/);
});

test('owner can permanently delete daily ledger and movement records after confirmation, without exposing deletion to sellers', () => {
  assert.match(html, /function deleteFinancialRecord\(collection,id\)/);
  assert.match(html, /cloud\.role!=='owner'\)return/);
  assert.match(html, /if\(!confirm\('حذف نهائي لـ '\+label/);
  assert.match(html, /data-delete-record="ledger"/);
  assert.match(html, /data-delete-record="charges"/);
  assert.match(html, /data-delete-record="charityEntries"/);
  assert.match(html, /data-delete-record="waste"/);
  assert.match(html, /data-delete-record="outsideWorkBread"/);
  assert.match(html, /data-delete-record="extras"/);
  assert.match(html, /for\(var ri=list\.length-1;ri>=0;ri--\)/);
  assert.doesNotMatch(html, /\.delete\(\)/);
});

test('owner receives a three-day reminder for full cloud backup exports', () => {
  assert.match(html, /id="backupReminder"/);
  assert.match(html, /72\*60\*60\*1000/);
  assert.match(html, /kawthar_last_export_at/);
  assert.match(html, /updateBackupReminder\(\)/);
  assert.match(html, /نسخة سحابية كاملة/);
});

test('financial deletions are recorded locally before mutation and filtered from offline merge paths', () => {
  assert.match(html, /FINANCIAL_TOMBSTONES_KEY/);
  assert.match(html, /function rememberFinancialDeletions\(entries\)/);
  assert.match(html, /if\(!rememberFinancialDeletions\(deletionMarkers\)\)/);
  assert.match(html, /applyFinancialTombstones\(cloud\.unbasedOffline\?mergeLocalAdditions/);
  assert.match(html, /applyFinancialTombstones\(previousBase/);
  assert.match(html, /clearTombstonesAlreadyAbsent\(remoteState\)/);
  assert.match(html, /تم تثبيت الحذف؛ جارٍ تأكيده في الحساب المشترك/);
});
test('backup restore migration serializes every write path and retains a pre-restore checkpoint', () => {
  const migration=fs.readFileSync(path.join(__dirname,'..','supabase','migrations','20261202152221_safe_full_backup_restore.sql'),'utf8');
  assert.match(migration,/private\.bakery_restore_gate/);
  assert.match(migration,/FOR SHARE/);
  assert.match(migration,/FOR UPDATE/);
  assert.match(migration,/BEFORE TRUNCATE/);
  assert.match(migration,/private\.bakery_restore_checkpoints/);
  assert.match(migration,/private\.bakery_restore_events/);
  assert.match(migration,/source_project_ref','svbrddhkhoqwztwxlbhj/);
  assert.match(migration,/extensions\.digest/);
  assert.match(migration,/TRUNCATE TABLE/);
  assert.match(migration,/REVOKE ALL ON FUNCTION public\.restore_bakery_backup/);
  assert.match(migration,/get_bakery_restore_checkpoint/);
});
test('backup RPC public wrappers are invoker-only and private audit foreign keys are indexed', () => {
  const migration=fs.readFileSync(path.join(__dirname,'..','supabase','migrations','20261202152902_tighten_backup_rpc_surface.sql'),'utf8');
  assert.match(migration,/SECURITY INVOKER/);
  assert.match(migration,/GRANT EXECUTE ON FUNCTION private/);
  assert.match(migration,/bakery_restore_checkpoints_actor_created_idx/);
  assert.match(migration,/bakery_restore_events_actor_restored_idx/);
  assert.match(migration,/bakery_restore_events_checkpoint_idx/);
});
test('cash expenses and worker wages each have explicit save controls with confirmed shared sync', () => {
  assert.match(html, /id="saveCharges"[^>]*>حفظ المصاريف<\/button>/);
  assert.match(html, /id="saveWages"[^>]*>حفظ الأجور<\/button>/);
  assert.match(html, /id="chargesSaveStatus"/);
  assert.match(html, /id="wagesSaveStatus"/);
  assert.match(html, /async function saveSectionNow\(button, status, successText\)/);
  assert.match(html, /var locallySaved=commit\(\);/);
  assert.match(html, /if\(!cloud\.ok\|\|navigator\.onLine===false\)/);
  assert.match(html, /cloud\.syncedRevision===cloud\.revision/);
  assert.match(html, /cloud\.syncedRevision===cloud\.revision/);
  assert.match(html, /تم تأكيد الحفظ في الحساب المشترك/);
  assert.match(html, /\$\('#saveCharges'\)\.addEventListener\('click'/);
  assert.match(html, /\$\('#saveWages'\)\.addEventListener\('click'/);
});

test('each charity donation is a separate timestamped bread entry', () => {
  assert.match(html, /id="charityAmount"/);
  assert.match(html, /id="charityAdd"/);
  assert.match(html, /charityEntries:\[\]/);
  assert.match(html, /d\.charityEntries=asList\(d\.charityEntries\)/);
  assert.match(html, /createdAt:new Date\(\)\.toISOString\(\)/);
  assert.match(html, /function renderCharity\(\)/);
  assert.match(html, /charityEntries\.reduce\(function\(total,entry\)/);
  assert.match(html, /timeZone:'Africa\/Casablanca'/);
  assert.doesNotMatch(html, /\$\('#charity'\)\.addEventListener/);
});

test('offline additions are persisted locally and merged without dropping append-only records', () => {
  assert.match(html, /localStorage\.setItem\(KEY, JSON\.stringify\(S\)\)/);
  assert.match(html, /navigator\.onLine===false/);
  assert.match(html, /function mergeLocalAdditions\(local,remote\)/);
  assert.match(html, /function isNetworkUnavailable\(error\)/);
  assert.match(html, /if\(!isNetworkUnavailable\(loadError\)\|\|!cachedState\)throw loadError/);
  assert.match(html, /window\.addEventListener\('online'/);
  assert.match(html, /cloud\.unbasedOffline\?mergeLocalAdditions/);
});

test('worker name suggestions are persisted independently from daily shifts', () => {
  assert.match(html, /workerNames:Array\.isArray\(src\.workerNames\)/);
  assert.match(html, /function rememberWorkerName\(value\)/);
  assert.match(html, /\$\$\('\[data-who\]'\)\.forEach/);
});

test('seller data is scoped by server RPC and never reads the raw shared-state table', () => {
  assert.match(html, /rpc\('get_bakery_app_state'\)/);
  assert.match(html, /function filterSellerState\(value\)/);
  assert.match(html, /function pullSharedState\(\)/);
  assert.match(html, /setInterval\(pullSharedState,8000\)/);
  assert.doesNotMatch(html, /from\('bakery_app_state'\)\.select/);
  assert.doesNotMatch(html, /from\('bakery_app_state'\)\.insert/);
  assert.doesNotMatch(html, /table:'bakery_app_state'/);
});

test('shop deliveries can be corrected through append-only owner revisions, while payments remain immutable', () => {
  assert.match(html, /data-shop-delivery-edit/);
  assert.match(html, /data-delivery-edit-save/);
  assert.match(html, /supersedes_id:current\.id/);
  assert.match(html, /function activeShopDeliveries\(shopId\)/);
  assert.match(html, /const ds=activeShopDeliveries\(x\.id\)/);
  assert.doesNotMatch(html, /from\('bakery_shop_deliveries'\)\.update/);
  assert.doesNotMatch(html, /from\('bakery_shop_payments'\)\.update/);
  assert.match(html, /💵 نقداً عند الاستلام/);
  assert.match(html, /📒 دين/);
});

test('owner incoming cash is labeled, noted optionally, and included in till calculation and receipt', () => {
  assert.match(html, /data-cash="add">↙ داخلة/);
  assert.match(html, /id="ownerCashNote"[^>]*placeholder="ملاحظة اختيارية"/);
  assert.match(html, /x\.direction==='add'\?'داخلة إلى الخزنة'/);
  assert.match(html, /ownerCash \+= x\.direction === 'add' \? num\(x\.amount\) : -num\(x\.amount\)/);
});

test('all collection event bindings use query-all rather than the single-element selector', () => {
  assert.doesNotMatch(html, /(?<!\$)\$\('[^']*'\)\.forEach/);
});

test('shop, delivery and payment additions are written to a local outbox before cloud sync', () => {
  assert.match(html, /function readShopOps\(\)/);
  assert.match(html, /function storeShopOps\(ops\)/);
  assert.match(html, /function queueShopInsert\(table,payload\)/);
  assert.match(html, /function syncPendingShopOps\(\)/);
  assert.match(html, /sb\.from\(op\.table\)\.insert\(op\.payload\)/);
  assert.match(html, /result\.error\.code==='23505'/);
  assert.match(html, /select\('id'\)\.eq\('id',op\.payload\.id\)\.maybeSingle\(\)/);
  assert.match(html, /var currentOps=readShopOps\(\)/);
  assert.match(html, /SHOP_OPS_KEY/);
  assert.match(html, /queueShopInsert\('bakery_shop_deliveries'/);
  assert.match(html, /queueShopInsert\('bakery_shop_payments'/);
  assert.match(html, /queueShopInsert\('bakery_shops'/);
  assert.match(html, /if\(cloud\.role==='owner'\)syncPendingShopOps\(\)/);
});

test('daily additions keep their entry fields until the local write succeeds', () => {
  assert.match(html, /var persisted=commit\(\);renderCharges\(\);[\s\S]*?if\(persisted\)\{\$\('#cLabel'\)\.value=''/);
  assert.match(html, /var persisted=commit\(\);renderDList\(\);renderDPreview\(\);[\s\S]*?if\(persisted\)\{\$\('#dName'\)\.value=''/);
  assert.match(html, /var persisted=commit\(\);renderWaste\(\);[\s\S]*?if\(persisted\)\{\$\('#wVal'\)\.value=''/);
});

test('all inline application scripts parse as valid JavaScript', () => {
  const scripts = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(match => match[1])
    .filter(source => source.trim().length > 0);
  assert.ok(scripts.length > 0, 'expected at least one inline application script');
  for (const source of scripts) {
    assert.doesNotThrow(() => new vm.Script(source));
  }
});

test('Kawthar brand logo is included in the app header and browser tab', () => {
  assert.ok(html.includes('<title>مخبزة الكوثر</title>'));
  assert.ok(html.includes('rel="icon" type="image/svg+xml" href="assets/logo.svg"'));
  assert.ok(html.includes('class="brand-logo" src="assets/logo.svg" alt="شعار مخبزة الكوثر"'));
  const logo = fs.readFileSync(path.join(__dirname, '..', 'assets', 'logo.svg'), 'utf8');
  assert.ok(logo.includes('مخبزة الكوثر'));
  assert.ok(logo.includes('خبز طازج يومياً'));
});

test('login initialization safely handles optional dynamic worker controls', () => {
  assert.match(html, /if \(whoInput\) whoInput\.value = e\.who/);
  assert.match(html, /if \(payInput\) payInput\.value = e\.paid/);
  assert.match(html, /if \(breadInput\) breadInput\.value = e\.bread/);
  assert.match(html, /if \(pi\) \{ pi\.placeholder[\s\S]*?pi\.disabled = r\.owner; \}/);
});

test('developer tag is visible only after authentication and uses the requested handle', () => {
  assert.match(html, /id="developerTag" hidden>المطوّر @_eyu8<\/span>/);
  assert.ok(html.includes("function showLogin(show){ $('#loginGate').style.display=show?'grid':'none'; $('#developerTag').hidden=show; }"));
});

test('PWA manifest is linked and configured for standalone Arabic installation', () => {
  assert.match(html, /rel="manifest" href="manifest\.webmanifest"/);
  assert.match(html, /navigator\.serviceWorker\.register\('\.\/sw\.js'\)/);
  assert.doesNotMatch(html, /beforeinstallprompt/);
  assert.doesNotMatch(html, /id="installApp"/);
  assert.doesNotMatch(html, /id="shortcutHelp"/);
  const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'manifest.webmanifest'), 'utf8'));
  assert.equal(manifest.name, 'مخبزة الكوثر');
  assert.equal(manifest.lang, 'ar');
  assert.equal(manifest.dir, 'rtl');
  assert.equal(manifest.display, 'standalone');
  assert.ok(manifest.icons.some(icon => icon.sizes === 'any' && icon.type === 'image/svg+xml' && icon.purpose === 'any'));
  assert.ok(manifest.icons.every(icon => icon.purpose !== 'maskable'), 'do not declare the circular logo maskable without a dedicated safe-zone asset');
  const sw = fs.readFileSync(path.join(__dirname, '..', 'sw.js'), 'utf8');
  assert.match(sw, /kawthar-bakery-shell-v\d+/);
});

test('service worker provides an offline app shell without caching cross-origin account data', () => {
  const sw = fs.readFileSync(path.join(__dirname, '..', 'sw.js'), 'utf8');
  assert.match(sw, /caches\.open\(CACHE_NAME\)/);
  assert.match(sw, /request\.mode === 'navigate'/);
  assert.match(sw, /url\.origin !== self\.location\.origin/);
  assert.match(sw, /request\.method !== 'GET'/);
});

test('a missing optional daily summary cell cannot abort a valid login', () => {
  assert.match(html, /var dueCell = \$\('#wd-' \+ id\);[\s\S]*?if \(dueCell\) dueCell\.innerHTML/);
  assert.match(html, /try \{ window\.__bakeryLoginStage='render-daily-view'; refreshDay\(\); renderBadge\(\); \}[\s\S]*?catch\(renderError\)/);
  assert.match(html, /Post-login daily view rendering failed:/);
});

test('post-auth diagnostics identify the failing initialization stage and expose a short stack', () => {
  assert.match(html, /window\.__bakeryLoginStage='load-shared-state'/);
  assert.match(html, /window\.__bakeryLoginStage='render-daily-view'/);
  assert.match(html, /window\.__bakeryLoginStage='select-home-tab'/);
  assert.match(html, /window\.__bakeryLoginStage='load-shop-data'/);
  assert.match(html, /\[مرحلة: '\+stage\+']/);
  assert.match(html, /showLogin\(true\);/);
});

test('service worker version changes to invalidate previously cached application shell', () => {
  const sw = fs.readFileSync(path.join(__dirname, '..', 'sw.js'), 'utf8');
  assert.match(sw, /kawthar-bakery-shell-v\d+/);
  assert.match(sw, /self\.skipWaiting\(\)/);
  assert.match(sw, /self\.clients\.claim\(\)/);
});

test('worker administration has bounded waits and prevents duplicate submissions', () => {
  assert.match(html, /withTimeout\(sb\.auth\.getSession\(\),10000/);
  assert.match(html, /withTimeout\(sb\.functions\.invoke\('bakery-admin-password'/);
  assert.match(html, /if\(btn\.disabled\)return/);
  assert.match(html, /احتفظنا بالبيانات المدخلة/);
});

test('shop deliveries require an explicit cash or debt payment method and debts are split by source', () => {
  assert.match(html, /data-delivery-method=/);
  assert.match(html, /value="cash">💵 نقداً عند الاستلام/);
  assert.match(html, /value="debt">📒 دين/);
  assert.match(html, /payment_method:method/);
  assert.match(html, /<h2>ديون المحلات<\/h2>/);
  assert.match(html, /<h2>ديون المخبزة<\/h2>/);
});


test('house, owner and bakery-consumption movements show recorded quantities and support append-only corrections', () => {
  assert.match(html, /id="ownerMovementList"/);
  assert.match(html, /id="houseMovementList"/);
  assert.match(html, /id="workerUseList" class="movement-list"/);
  assert.match(html, /data-edit-extra=/);
  assert.match(html, /function activeExtras\(records\)/);
  assert.match(html, /supersedes:original\.id,corrects:original\.id/);
  assert.match(html, /تم حفظ التصحيح مع الاحتفاظ بالحركة الأصلية في سجل المراجعة/);
});

test('worker management accepts six-character passwords, preloads the requested worker and supports safe disable/reactivation', () => {
  assert.match(html, /id="workerName" type="text" placeholder="اكتب اسم العامل الجديد" autocomplete="off"><\/input>|id="workerName" type="text" placeholder="اكتب اسم العامل الجديد" autocomplete="off"/);
  assert.match(html, /id="workerUsername" type="text" placeholder="مثال: YSF" autocomplete="off"/);
  assert.match(html, /id="workerSave" type="button" style="width:100%">إضافة عامل جديد<\/button>/);
  assert.doesNotMatch(html, /id="workerName"[^>]*value="يوسف حمو"/);
  assert.doesNotMatch(html, /id="workerUsername"[^>]*value="YSF"/);
  assert.match(html, /id="workerPassword" type="password" placeholder="6 أحرف على الأقل"/);
  assert.doesNotMatch(html, /202600/);
  assert.match(html, /password&&password\.length<6/);
  assert.match(html, /data-toggle-worker=/);
  assert.match(html, /set-worker-status/);
  assert.match(html, /اسم الدخول ثابت للحفاظ على ربط الحساب/);
});

test('outside-work bread payment decision is made only in the owner close-day review', () => {
  assert.match(html, /id="outsideBreadReviewCard"/);
  assert.match(html, /id="outsideBreadReviewList"/);
  assert.match(html, /d\.outsideWorkBread\.push\(\{id:uid\(\),name:name,loaves:qty,paymentDecision:null/);
  assert.doesNotMatch(html, /id="outsideBreadDemand"/);
  assert.match(html, /data-outside-decision="demand"/);
  assert.match(html, /data-outside-decision="no_demand"/);
  assert.match(html, /outsideBreadDecision\(entry\)==='pending'/);
  assert.match(html, /S\.ledger\.push\(\{id:debtId,date:cur,name:entry\.name,type:'debt',loaves:Number\(entry\.loaves\),amt:amount,source:'outside_work_bread'/);
  assert.match(html, /convertedToDebtId:debtId/);
  assert.match(html, /e\.source !== 'outside_work_bread'/);
  assert.doesNotMatch(html, /data-convert-outside/);
});
test('outside-work bread remains a single net deduction whether or not a debt is created', () => {
  assert.match(html, /var outsideWorkBreadVal = outsideWorkBreadN \* dayPrice/);
  assert.match(html, /- outsideWorkBreadVal/);
  assert.match(html, /source !== 'outside_work_bread'/);
});
test('bakery UI uses a consistent icon and surface system without external icon dependencies', () => {
  assert.match(html, /function decorateBakeryIcons\(\)/);
  assert.match(html, /section-heading-icon/);
  assert.ok(html.includes('[/حركات صاحب العمل/'));
  assert.match(html, /--shadow-strong/);
  assert.match(html, /tabs button\.on\{background:var\(--accent\)/);
});

test('owner cash movements include an incoming-to-till entry with an optional note and receipt detail', () => {
  assert.match(html, /data-cash="add">↙ داخلة/);
  assert.match(html, /id="ownerCashNote"[^>]*placeholder="ملاحظة اختيارية"/);
  assert.match(html, /addExtra\('owner_cash',\{amount:amount,direction:direction,note:\$\('#ownerCashNote'\)\.value\.trim\(\)\}\)/);
  assert.match(html, /x\.direction === 'add' \? num\(x\.amount\) : -num\(x\.amount\)/);
  assert.match(html, /داخلة إلى الخزنة/);
  assert.match(html, /owner-movements-card/);
});

test('shop delivery corrections are append-only and every displayed total uses only the active revision', () => {
  assert.match(html, /function activeShopDeliveries\(shopId\)/);
  assert.match(html, /if\(v\.supersedes_id\)superseded\[v\.supersedes_id\]=true;/);
  assert.match(html, /data-shop-delivery-edit=/);
  assert.match(html, /data-edit-delivery-qty=/);
  assert.match(html, /data-edit-delivery-price=/);
  assert.match(html, /data-edit-delivery-method=/);
  assert.match(html, /data-delivery-edit-save=/);
  assert.match(html, /supersedes_id:current\.id/);
  assert.match(html, /var deliveries=activeShopDeliveries\(shop\.id\)/);
  assert.match(html, /const ds=activeShopDeliveries\(x\.id\)/);
  assert.match(html, /💵 نقداً عند الاستلام/);
  assert.match(html, /📒 دين/);
  const migration = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261202142254_add_shop_delivery_revision_chain.sql'), 'utf8');
  assert.match(migration, /bakery_shop_deliveries_one_revision_per_record/);
  assert.match(migration, /Only the bakery owner may correct shop deliveries/);
  assert.match(migration, /ON DELETE RESTRICT/);
});

test('whole-rial shop amounts are enforced by validated PostgreSQL constraints as well as the UI', () => {
  const migration = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261202174500_enforce_whole_rial_shop_amounts.sql'), 'utf8');
  assert.match(migration, /unit_price_riyal = trunc\\(unit_price_riyal\\)/);
  assert.match(migration, /amount_riyal = trunc\\(amount_riyal\\)/);
  assert.match(migration, /VALIDATE CONSTRAINT/);
  const contracts = fs.readFileSync(path.join(__dirname, 'db', 'whole-rial-contracts.sql'), 'utf8');
  assert.match(contracts, /34\\.5/);
  assert.match(contracts, /20\\.5/);
  assert.match(contracts, /fractional delivery unit price must be rejected/);
  assert.match(contracts, /fractional payment amount must be rejected/);
});
