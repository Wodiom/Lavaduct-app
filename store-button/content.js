// Turns the Chrome Web Store's install button into an Add to Firefox button
// that hands the extension to Lavaduct. Requests reach the app through
// lavaductTransport, which transport.js defines before this script runs.
const ADD_LABEL = `Add to ${lavaductTransport.browser}`;
const REMOVE_LABEL = `Remove from ${lavaductTransport.browser}`;

// Colors: orange = add (dark text), red = remove (white text).
const ADD_PAINT = { bg: '#EF7A3B', fg: '#1F0A05' };
const REMOVE_PAINT = { bg: '#B23B32', fg: '#FFFFFF' };
const CARD_BG = '#1F0A05';
const BAR_COLOR = '#EF7A3B';
const REMOVE_BAR_COLOR = '#B23B32';
const FAILED_COLOR = '#FF6369';
const SLOW_COLOR = '#FFC53D';

// How long to wait before giving up on the app.
const REACH_TIMEOUT_MS = 30 * 1000;       // install: no sign of the app at all
const SLOW_INSTALL_MS = 20 * 60 * 1000;   // install: still converting
const REMOVE_TIMEOUT_MS = 60 * 1000;      // remove: no final answer

function installLavaduct(extId, name, btn) {
  // The click time scopes every progress poll to this install.
  const since = Date.now();
  const gen = startProgress(extId, 'Opening Lavaduct…', 'Starting the converter', 0.04, BAR_COLOR);
  if (btn) renderProgress(btn);
  let lastError = '';
  const req = lavaductTransport.install(extId, name);
  req.then((res) => { if (res && res.error) lastError = res.error; }, () => {});
  pollInstall(gen, extId, since, () => lastError);
}

// ---- Installed state ------------------------------------------------------
// Whether each store extension (by CWS id) is installed in Firefox, so the
// page can show our Remove button instead of our Add button. Filled lazily by
// asking the app through the transport; a resolved answer that changes state
// re-runs apply() to repaint the button.
const installedById = new Map();      // id -> boolean (definitive answers only)
const installedInFlight = new Set();  // ids with a query in progress
const installedTried = new Map();     // id -> last attempt ms (backoff)

function currentDetailId() {
  const m = window.location.pathname.match(/\/detail\/[^/]+\/([a-z]{32})/);
  return m ? m[1] : null;
}

function isInstalledNow() {
  const id = currentDetailId();
  return !!(id && installedById.get(id) === true);
}

function desiredLabel() {
  return isInstalledNow() ? REMOVE_LABEL : ADD_LABEL;
}

function desiredPaint() {
  return isInstalledNow() ? REMOVE_PAINT : ADD_PAINT;
}

// The Chrome Web Store localizes and even declines its button labels ("Add to
// Chrome", "Hinzufügen", "Přidat do Chromu", "Добавяне") and translates the
// "Chrome Web Store" brand in its logo/footer links, so matching on text is
// unreliable and mislabels the logo. Match by structure instead.
const BANNER_BTN_SEL = 'button[jsname="oGfC5c"]'; // the "install Chrome" promo banner button
// The install button carries jsname="wQO0od" once the page is hydrated (and in
// a Chromium engine); in Firefox the store drops that binding and instead
// renders the button disabled, since it can't install to Chrome from here.
// Either signal, or our own relabel, identifies it without reading its
// localized text.
const CTA_JSNAME_SEL = 'button[jsname="wQO0od"]';

// Buttons we've already relabelled or injected, so a state flip repaints them.
function isOurLabel(text) {
  const t = (text || '').toLowerCase().trim();
  return t.includes(ADD_LABEL.toLowerCase()) || t.includes(REMOVE_LABEL.toLowerCase());
}

function isStoreCta(btn) {
  if (!btn || btn.tagName !== 'BUTTON') return false;
  if (btn.classList.contains('lv-install') || btn.dataset.lvProgress) return false;
  if (btn.matches(CTA_JSNAME_SEL)) return true;
  if (isOurLabel(btn.textContent || '')) return true; // our relabelled store button
  // The disabled install pill Firefox gets; width guard skips 40px icon buttons.
  const disabled = btn.hasAttribute('disabled') || btn.getAttribute('aria-disabled') === 'true';
  return disabled && btn.offsetWidth > 60;
}

// Style our own injected button (not a repurposed store button) for the
// current add/remove state.
function paintInjected(btn) {
  const label = desiredLabel();
  // Steady-state no-op: bail once the button already reflects the desired mode.
  // Assigning textContent replaces child nodes, a childList mutation that would
  // re-fire the MutationObserver into apply() forever. The dataset flag (an
  // attribute, not watched) gates all writes so a stable state mutates nothing.
  if (btn.dataset.lvMode === label) return;
  const paint = desiredPaint();
  btn.dataset.lvMode = label;
  btn.textContent = label;
  btn.style.cssText = LV_BTN_CSS;
  btn.style.background = paint.bg;
  btn.style.color = paint.fg;
}

// The app's yes/no from an installed-state reply, or null when there's no real
// answer. When the app can't be reached the background still says
// installed: false, but marks the reply with state 'unreachable' or an error,
// and that "false" means nothing.
function installedAnswer(res) {
  if (!res || res.state === 'unreachable' || res.error) return null;
  return typeof res.installed === 'boolean' ? res.installed : null;
}

function refreshInstalled(id) {
  // Query once per id and keep the definitive answer. Install/remove update the
  // cache directly, so there's no need to re-poll on every mutation.
  if (!id || installedInFlight.has(id) || installedById.has(id)) return;
  const now = Date.now();
  if (now - (installedTried.get(id) || 0) < 1500) return; // backoff if app unreachable
  installedTried.set(id, now);
  installedInFlight.add(id);
  lavaductTransport.installed(id).then(
    (res) => {
      installedInFlight.delete(id);
      const installed = installedAnswer(res);
      if (installed !== null) {
        installedById.set(id, installed);
        apply(); // repaint with the real state
      }
      // No definitive answer (app unreachable): leave uncached so a later tick
      // retries. The button stays our Add button until then.
    },
    () => { installedInFlight.delete(id); }
  );
}

// Our Remove button's click: ask the app to remove the installed add-on, then
// follow the removal through its progress reports.
function removeLavaduct(id, btn) {
  const gen = startProgress(id, 'Removing…', 'Opening Lavaduct', 0.04, REMOVE_BAR_COLOR);
  if (btn) renderProgress(btn);
  requestRemoval(gen, id, false);
}

// Sends the removal (restart: true once the user agreed to restart Firefox)
// and polls for its outcome, scoped to this request by its own `since`.
function requestRemoval(gen, id, restart) {
  const since = Date.now();
  lavaductTransport.remove(id, restart).catch(() => {});
  const startedAt = Date.now();
  const tick = async () => {
    if (gen !== pollGen) return;
    const state = await askProgress(id, since);
    if (gen !== pollGen) return;
    const s = state && state.state;

    if (s === 'active') {
      setState(state.title || 'Removing…', state.subtitle || '',
               Math.max(0.04, state.fraction || 0), REMOVE_BAR_COLOR);
    } else if (s === 'done') {
      installedById.set(id, false);
      setState(state.title || 'Removed', state.subtitle || '', 1, REMOVE_BAR_COLOR);
      // Return the card to our Add button shortly.
      setTimeout(() => { if (gen === pollGen) dismissProgress(); }, 1200);
      return;
    } else if (s === 'failed') {
      const action = state.restart
        ? { label: 'Restart Firefox', run: () => restartToRemove(gen, id) }
        : null;
      setState(state.title || "Couldn't remove it",
               state.message || 'Open Lavaduct for details.', 1, FAILED_COLOR, action);
      return;
    } else if (await isGone(id)) {
      // No report from the app, but the add-on is already gone.
      if (gen !== pollGen) return;
      installedById.set(id, false);
      dismissProgress();
      return;
    }
    if (gen !== pollGen) return;
    if (Date.now() - startedAt > REMOVE_TIMEOUT_MS) {
      setState("Couldn't remove it", 'Open Lavaduct to remove it.', 1, FAILED_COLOR);
      return;
    }
    setTimeout(tick, 800);
  };
  tick();
}

// The card's Restart Firefox action: Firefox lets this add-on go only on a
// restart, which the app does on request. The page reloads with Firefox, so
// polling past this point mostly covers the app refusing.
function restartToRemove(gen, id) {
  if (gen !== pollGen) return;
  setState('Restarting Firefox…', 'Firefox will restart once. Your tabs come back.',
           0.5, REMOVE_BAR_COLOR);
  requestRemoval(gen, id, true);
}

// True only when the app definitively says the add-on isn't installed.
async function isGone(id) {
  try {
    const req = lavaductTransport.installed(id);
    req.catch(() => {});
    const res = await Promise.race([
      req, new Promise(resolve => setTimeout(() => resolve(null), 2000)),
    ]);
    return installedAnswer(res) === false;
  } catch (e) {
    return false;
  }
}

function removeChromePromos() {
  // Three locale-independent nags:
  //   1. The blue "Switch to Chrome to install extensions and themes" banner,
  //      located via the stable jsname of its "install Chrome" button.
  //   2. The "Switch to Chrome?" promo modal, identified by its stable
  //      aria-labelledby="promo-header" (the visible copy is localized, and in
  //      some locales, e.g. Japanese, omits the word "Google" entirely).
  //   3. The "Switch to Chrome?" callout in the top right corner, which sits
  //      over the install button. It's a frame from ogs.google.com this
  //      script can't reach into, so the frame itself goes. Its src stays
  //      about:blank while Google's script fills it; the frame is named
  //      "callout".
  // Every match, not just the first: a client-side navigation can leave an
  // earlier, already-hidden copy in the DOM, and querySelector would return
  // that one and stop.
  for (const bannerBtn of document.querySelectorAll(BANNER_BTN_SEL)) {
    const row = promoRow(bannerBtn);
    if (row && row.style.display !== 'none') row.style.display = 'none';
  }

  for (const frame of document.querySelectorAll('iframe[name="callout"], iframe[src*="ogs.google.com/widget/callout"]')) {
    if (frame.style.display !== 'none') frame.style.setProperty('display', 'none', 'important');
  }

  let hidModal = false;
  for (const el of document.querySelectorAll('[aria-labelledby="promo-header"]')) {
    if (promoHidden.has(el)) continue;
    promoHidden.add(el);
    if (hideChromeModal(el)) hidModal = true;
  }
  // A full-screen modal locks page scroll (inline overflow:hidden); hiding the
  // overlay leaves that lock in place, so clear it.
  if (hidModal) {
    document.documentElement.style.overflow = '';
    document.body.style.overflow = '';
  }
}

// Modals we've already hidden, so the pass stays idempotent without measuring
// them (see promoRow: heights are unreliable here).
const promoHidden = new WeakSet();

// The banner row: climb from the "install Chrome" button to the highest
// ancestor that still holds nothing but the promo, so the whole blue bar goes,
// not just its button.
//
// The walk can't lean on measured heights. A store page that loads in a tab
// that isn't visible (a link opened in the background, or a hidden window)
// reports every height as 0, and the old "is it taller than 0 and shorter
// than a banner" test then hid nothing at all. Text length is the
// layout-independent signal: an ancestor that pulls in page content jumps from
// the banner's one sentence to hundreds of characters.
function promoRow(btn) {
  const base = btn.textContent.trim().length; // "Install Chrome" and its translations
  const limit = Math.max(base * 6, 200);      // room for the banner's own sentence
  let el = btn, row = null;
  for (let i = 0; i < 6 && el && el !== document.body; i++) {
    if (/^(MAIN|SECTION|HEADER|FOOTER|NAV|ASIDE|BODY)$/.test(el.tagName)) break;
    if (el.textContent.trim().length > limit) break;
    // Only trust a height that exists: 0 means "not measurable here", not "empty".
    if (el.offsetHeight > 160) break;
    row = el;
    el = el.parentElement;
  }
  return row;
}

// Hide the whole modal overlay (dialog card + dimming backdrop), not just the
// card; otherwise the backdrop stays and swallows every click. Walk up to the
// dialog/fixed wrapper that holds both layers.
function hideChromeModal(el) {
  let node = el;
  for (let i = 0; i < 8 && node && node !== document.body; i++) {
    const role = node.getAttribute && node.getAttribute('role');
    if (
      node.tagName === 'DIALOG' ||
      role === 'dialog' ||
      role === 'alertdialog' ||
      getComputedStyle(node).position === 'fixed'
    ) {
      node.style.display = 'none';
      return true;
    }
    node = node.parentElement;
  }
  el.style.display = 'none';
  return true;
}

// Pill styling for the button we inject ourselves (also reapplied after a
// progress-card dismissal, which wipes inline styles).
const LV_BTN_CSS =
  'display:inline-flex;align-items:center;margin:10px 0;padding:10px 20px;' +
  `background:${ADD_PAINT.bg};color:${ADD_PAINT.fg};border:none;border-radius:99px;` +
  'font:600 14px/1 system-ui,-apple-system,BlinkMacSystemFont,sans-serif;cursor:pointer;' +
  // The title header is a grid; without these the button gets squeezed into
  // a ~60px column and the label wraps.
  'white-space:nowrap;width:max-content';

// The store's client-side router omits its install button entirely on
// non-Chrome browsers: the initial server-rendered HTML has one (we relabel
// it), but SPA navigation re-renders the header without it, leaving nothing
// to repurpose, so the button "disappears" when browsing between extensions.
// Inject our own below the title whenever a detail page has no button at all.
// A surviving store button (relabeled or not) or live progress card, other
// than `skip` (our own injected button).
function storeInstallButton(skip) {
  for (const btn of document.querySelectorAll('button, [role="button"], a')) {
    if (btn === skip) continue;
    if (btn.dataset.lvProgress) return btn;
    // Google keeps previous SPA views in the DOM inside display:none
    // containers; their leftover buttons don't count as present.
    if (!btn.offsetHeight) continue;
    if (isStoreCta(btn)) return btn;
  }
  return null;
}

function ensureInstallButton() {
  const injected = document.querySelector('.lv-install');
  // Never touch an injected button that became the live progress card.
  if (injected && injected.dataset.lvProgress) return;
  const onDetail = /\/detail\/[^/]+\/[a-z]{32}/.test(window.location.pathname);
  const store = storeInstallButton(injected);
  // A hidden injected button sits in a dead SPA view: stale, replace it.
  const keep = onDetail && !store && injected && injected.offsetHeight > 0;
  if (injected && !keep) injected.remove();
  // Keeping our live injected button: refresh its label, since an install or
  // remove may have changed the state and Google never re-renders our node.
  if (keep) { paintInjected(injected); return; }
  if (!onDetail || store) return;
  // Anchor on the visible title, not the first <h1> (that can be a dead view).
  const h1 = [...document.querySelectorAll('h1')].find(el => el.offsetHeight > 0);
  if (!h1) return; // header not rendered yet; the next mutation tick retries
  const btn = document.createElement('button');
  btn.className = 'lv-install';
  paintInjected(btn);
  h1.insertAdjacentElement('afterend', btn);
  // An install is running for this page and the SPA dropped the node that was
  // showing progress: the fresh button becomes the progress card.
  if (installState && window.location.pathname === installState.path) renderProgress(btn);
}

function enableInstallButton() {
  if (!/\/detail\/[^/]+\/[a-z]{32}/.test(window.location.pathname)) return;
  const label = desiredLabel();
  const paint = desiredPaint();
  // Match the store's install button structurally via isStoreCta (jsname, or
  // the disabled install pill Firefox gets), never by its localized and
  // sometimes Chrome-less label, which also mislabeled the store logo.
  for (const btn of document.querySelectorAll('button')) {
    if (!isStoreCta(btn)) continue;
    // isStoreCta already skips progress cards; drop buttons in dead SPA views.
    if (!btn.offsetHeight) continue;

    // An install is running for THIS page and the SPA re-rendered the button
    // back to its store label: re-adopt it as the progress card.
    if (installState && window.location.pathname === installState.path) {
      renderProgress(btn);
      continue;
    }

    // The store disables the button on non-Chrome browsers; re-enable it.
    if (btn.hasAttribute('disabled')) btn.removeAttribute('disabled');
    btn.removeAttribute('aria-disabled');
    btn.style.pointerEvents = 'auto';

    // Paint it the app's brand color so the repurposed button reads as "ours",
    // not Google's. setProperty(..., 'important') beats the store's own rules.
    btn.style.setProperty('background', paint.bg, 'important');
    btn.style.setProperty('color', paint.fg, 'important');
    btn.style.setProperty('border-color', paint.bg, 'important');

    // The button carries a single label text node (verified across locales);
    // rewrite it in place, preserving Google's font-bearing spans. Google resets
    // the label to its store text on SPA navigation, so relabel on every pass.
    const changeText = (el) => {
      for (const child of el.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) {
          if (child.nodeValue.trim() && child.nodeValue.trim() !== label) {
            child.nodeValue = label;
          }
        } else if (child.nodeType === Node.ELEMENT_NODE) {
          // Inherit the button text color over Google's per-span colors.
          child.style.setProperty('color', paint.fg, 'important');
          changeText(child);
        }
      }
    };
    changeText(btn);
  }
}

// The store is an SPA: it swaps page content via the History API without a full reload.
// We run on every store page (run_at document_start, so document.body may not exist yet)
// and keep a MutationObserver live for the whole session so client-side navigations are
// handled without a manual reload.
function apply() {
  removeChromePromos();
  enableInstallButton();
  ensureInstallButton();
  refreshInstalled(currentDetailId());
}

// Bursts are cheap to coalesce and apply() walks every button on the page, so
// collapse a hydration storm into one pass per frame.
let applyQueued = false;
function queueApply() {
  if (applyQueued) return;
  applyQueued = true;
  const run = () => {
    if (!applyQueued) return;
    applyQueued = false;
    apply();
  };
  // rAF alone stalls forever in a tab that isn't visible: the callback never
  // runs, `applyQueued` stays latched, and every later mutation is swallowed,
  // so the page keeps the promo banner and never gets our Add button, even
  // after the user switches to it. The timer keeps firing there, so whichever
  // wins does the pass and the other one no-ops.
  requestAnimationFrame(run);
  setTimeout(run, 100);
}

// The store's router swaps the page without a load event, and the promo banner
// can land a second or two later, after the mutation burst we coalesced into
// one pass. Treat a URL change like a fresh load and re-run on the same short
// schedule.
let lastHref = location.href;
function onMutation() {
  if (location.href !== lastHref) settle();
  else queueApply();
}

// A full page load finishes differently from an SPA navigation: the server-rendered
// install button is already in the DOM, and the store's client code only flips it to
// disabled (Firefox can't install to Chrome), an attribute change with no node churn.
// So re-run for a few seconds after load instead of trusting the observer to fire.
function settle() {
  lastHref = location.href;
  apply();
  for (const ms of [250, 750, 1500, 3000]) setTimeout(apply, ms);
}

function start() {
  apply();
  // Content scripts run in an isolated world, so we can't hook the page's history.pushState
  // to catch SPA navigations. The MutationObserver is the reliable signal: every client-side
  // route change swaps DOM nodes, which fires this. It stays live for the whole session, so
  // navigating into an extension without a reload is handled. popstate covers back/forward.
  // The attribute filter is what catches the store disabling its install button on a hard
  // load; childList alone leaves the button reading "Add to Chrome" until something else
  // happens to swap a node. characterData matters just as much: the store's renderer
  // rewrites the button's text node in place (same node, same attributes), which put our
  // label back to "Add to Chrome" until an unrelated mutation happened to fire, so the
  // button flickered between the two labels. Our own relabel only writes when the text
  // actually differs, so watching it can't feed itself.
  new MutationObserver(onMutation).observe(document.documentElement, {
    childList: true,
    subtree: true,
    characterData: true,
    attributes: true,
    attributeFilter: ['disabled', 'aria-disabled', 'jsname'],
  });
  window.addEventListener('popstate', settle);
  if (document.readyState === 'complete') settle();
  else window.addEventListener('load', settle, { once: true });
}

document.addEventListener('click', (e) => {
  const btn = e.target.closest('button, [role="button"], a');
  if (!btn || btn.dataset.lvProgress) return;

  const text = (btn.textContent || '').toLowerCase().trim();
  // Act on our own button (injected or relabelled) or the store's install
  // button, identified structurally by isStoreCta.
  if (!isStoreCta(btn) && !btn.classList.contains('lv-install')) return;

  // Store URL is /detail/<slug>/<id>. Capture both: the slug names the
  // extension so it isn't named after the random-looking id.
  const match = window.location.pathname.match(/\/detail\/([^/]+)\/([a-z]{32})/);
  if (!match) return;
  e.preventDefault();
  e.stopPropagation();
  if (text.includes(REMOVE_LABEL.toLowerCase())) {
    removeLavaduct(match[2], btn);
    return;
  }
  // The store title is "<Extension Name> - <Chrome Web Store>", the suffix
  // localized but always keeping the Latin word "Chrome"; drop that trailing
  // segment. De-slugged URL segment is the fallback.
  const fromTitle = document.title
    .replace(/\s*[-–|]\s*[^-–|]*chrome[^-–|]*\s*$/i, '')
    .trim();
  const fromSlug = decodeURIComponent(match[1])
    .replace(/-/g, ' ')
    .replace(/\b\w/g, c => c.toUpperCase());
  installLavaduct(match[2], fromTitle || fromSlug, btn);
}, true);

// ---- In-place progress card -----------------------------------------------
// Lavaduct runs the conversion in its own window; we poll it through the
// transport and render a progress card IN PLACE of the install button. The
// store SPA can re-render the button node mid-install, so all state lives in
// `installState` and enableInstallButton() re-adopts any reset button.

let installState = null; // { path, id, title, sub, fraction, color, action }
let pollGen = 0; // bumping cancels any in-flight polling loop
// Original button markup, saved before we replace it with the progress card.
// Restoring innerHTML (not textContent) keeps Google's font-bearing spans, so
// the button doesn't fall back to a generic font after dismissal.
const origMarkup = new WeakMap();

function renderProgress(btn) {
  if (!installState) return;
  btn.dataset.lvProgress = '1';
  if (btn.hasAttribute('disabled')) btn.removeAttribute('disabled');
  // Let the button grow into a card: the store gives it a fixed pill height.
  btn.style.setProperty('background', CARD_BG, 'important');
  btn.style.setProperty('border-color', CARD_BG, 'important');
  btn.style.setProperty('height', 'auto', 'important');
  btn.style.setProperty('min-height', '0', 'important');
  btn.style.setProperty('max-width', 'none', 'important');
  btn.style.setProperty('border-radius', '14px', 'important');
  btn.style.setProperty('box-shadow', '0 8px 30px rgba(0,0,0,.35)', 'important');
  btn.style.pointerEvents = 'none';

  let box = btn.querySelector('.lv-box');
  if (!box) {
    if (!origMarkup.has(btn)) origMarkup.set(btn, btn.innerHTML);
    btn.textContent = '';
    box = document.createElement('span');
    box.className = 'lv-box';
    box.style.cssText =
      'display:flex;flex-direction:column;align-items:stretch;text-align:left;' +
      'width:340px;max-width:75vw;padding:14px 18px;' +
      'font:13px/1.4 system-ui,-apple-system,BlinkMacSystemFont,sans-serif';
    box.innerHTML =
      '<span style="display:flex;justify-content:space-between;align-items:baseline">' +
      '<span class="lv-title" style="color:#fff;font-weight:600;font-size:15px;line-height:1.3"></span>' +
      '<span class="lv-close" style="pointer-events:auto;cursor:pointer;' +
      'color:rgba(255,255,255,.6);font-size:13px;padding:0 2px">✕</span></span>' +
      '<span class="lv-sub" style="color:rgba(255,255,255,.65);font-size:13px;' +
      'line-height:1.35;display:block;margin:2px 0 10px;min-height:1em"></span>' +
      '<span style="background:rgba(255,255,255,.15);border-radius:99px;height:6px;' +
      'overflow:hidden;display:block">' +
      `<span class="lv-bar" style="background:${BAR_COLOR};height:100%;width:4%;display:block;` +
      'border-radius:99px;transition:width .6s ease"></span></span>' +
      '<span class="lv-action" style="pointer-events:auto;cursor:pointer;display:none;' +
      `align-self:flex-start;margin-top:12px;padding:7px 14px;border-radius:99px;` +
      `background:${REMOVE_PAINT.bg};color:${REMOVE_PAINT.fg};font-weight:600;font-size:13px"></span>`;
    btn.appendChild(box);
    box.querySelector('.lv-close').addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      dismissProgress();
    });
    box.querySelector('.lv-action').addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      const action = installState && installState.action;
      if (action) action.run();
    });
  }
  box.querySelector('.lv-title').textContent = installState.title;
  const sub = box.querySelector('.lv-sub');
  sub.textContent = installState.sub || '';
  sub.title = installState.sub || '';
  const bar = box.querySelector('.lv-bar');
  bar.style.width = `${Math.round(installState.fraction * 100)}%`;
  bar.style.background = installState.color;
  const actionEl = box.querySelector('.lv-action');
  const action = installState.action;
  actionEl.textContent = action ? action.label : '';
  actionEl.style.display = action ? 'inline-block' : 'none';
}

// Put the button back to our Add button (✕ clicked).
function dismissProgress() {
  stopProgressPolling();
  installState = null;
  document.querySelectorAll('[data-lv-progress]').forEach((btn) => {
    delete btn.dataset.lvProgress;
    btn.style.cssText = '';
    const saved = origMarkup.get(btn);
    if (saved != null) {
      // Google's own spans back in place, original font included. The saved
      // markup already reads as our Add button (we relabel before any click).
      btn.innerHTML = saved;
      origMarkup.delete(btn);
    } else {
      // SPA replaced the node mid-install; no saved markup for this one.
      btn.textContent = ADD_LABEL;
    }
    if (btn.classList.contains('lv-install')) {
      // Our injected button has no store CSS classes: inline styles are all
      // it has, and the cssText reset above just wiped them. Clearing the
      // mode flag lets the apply() below repaint it for the current state.
      btn.style.cssText = LV_BTN_CSS;
      delete btn.dataset.lvMode;
      return;
    }
    btn.style.pointerEvents = 'auto';
    btn.style.setProperty('background', ADD_PAINT.bg, 'important');
    btn.style.setProperty('color', ADD_PAINT.fg, 'important');
    btn.style.setProperty('border-color', ADD_PAINT.bg, 'important');
  });
  // Reconcile the just-restored button(s) with the current install state: after
  // an install/remove the desired label may be our Remove label, not Add.
  apply();
}

function setState(title, sub, fraction, color, action = null) {
  installState = { ...installState, title, sub, fraction, color, action };
  document.querySelectorAll('[data-lv-progress]').forEach(renderProgress);
  // Adopt any freshly re-rendered (unmarked) button too.
  enableInstallButton();
}

function stopProgressPolling() {
  pollGen++;
}

// Claims the card for a new install or removal on this page and returns the
// poll generation that owns it.
function startProgress(id, title, sub, fraction, color) {
  const gen = ++pollGen;
  installState = { path: window.location.pathname, id };
  setState(title, sub, fraction, color);
  return gen;
}

// One progress poll, or null when nothing answered. Races a timeout: if
// anything between here and the app stalls, the transport's promise may never
// settle, and an await with no timeout would wedge the loop on its current
// card forever. The poll names this page's extension and the click time, so
// the app never hands it another install's progress or an earlier run's result.
async function askProgress(id, since) {
  try {
    const req = lavaductTransport.progress(id, since);
    req.catch(() => {});
    return await Promise.race([
      req,
      new Promise(resolve => setTimeout(() => resolve(null), 2500)),
    ]);
  } catch (e) {
    return null; // background asleep; try next tick
  }
}

function pollInstall(gen, id, since, installError) {
  const startedAt = Date.now();
  let sawActivity = false;
  let lastError = '';

  // Sequential loop, not setInterval: a native messaging round trip can take
  // well over a second. Overlapping ticks with a tight race timeout read as
  // "unreachable" even when the chain works.
  const tick = async () => {
    if (gen !== pollGen) return;
    const state = await askProgress(id, since);
    if (gen !== pollGen) return;
    const s = state && state.state;
    if (state && state.error) lastError = state.error;
    const elapsed = Date.now() - startedAt;

    if (elapsed > SLOW_INSTALL_MS && s !== 'done' && s !== 'failed') {
      setState('Still working…',
               'This is taking longer than usual. Open Lavaduct to check on it.', 1, SLOW_COLOR);
      return;
    }
    if (s === 'active') {
      sawActivity = true;
      setState(state.title || 'Converting…', state.subtitle || '',
               Math.max(0.04, state.fraction || 0), BAR_COLOR);
    } else if (s === 'done') {
      // Installs that arrive the next time Firefox opens aren't installed yet;
      // forget the cached answer so the page asks the app again.
      if (state.pending) installedById.delete(id);
      else installedById.set(id, true);
      setState(state.title || 'Installed', state.subtitle || '', 1, BAR_COLOR);
      // Let the success message land, then close the card on its own.
      setTimeout(() => { if (gen === pollGen) dismissProgress(); }, 2500);
      return;
    } else if (s === 'failed') {
      setState(state.title || 'Install failed',
               state.message || 'Open Lavaduct for details.', 1, FAILED_COLOR);
      return;
    } else if (!sawActivity && elapsed > REACH_TIMEOUT_MS) {
      const error = lastError || installError();
      setState("Couldn't reach Lavaduct",
               error ? `Open Lavaduct, then try again. (${error})`
                     : 'Open Lavaduct, then try again.',
               1, FAILED_COLOR);
      return;
    }
    // 'waiting' or no answer: the card keeps its current state.
    setTimeout(tick, 800);
  };
  tick();
}

// Start last: enableInstallButton()/ensureInstallButton() read `installState`,
// declared above with `let`, so kicking off while the script is still evaluating
// throws a ReferenceError and takes the whole content script down: no observer,
// no click handler, nothing. That happens whenever body already exists when we
// run, e.g. when the script lands in a store tab that had already loaded before
// the add-on was installed or updated.
if (document.body) {
  start();
} else {
  document.addEventListener('DOMContentLoaded', start, { once: true });
}
