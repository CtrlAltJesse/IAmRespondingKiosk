// Tests for extensions/iar-autologin/content.js using jsdom.
//   cd tests && npm install && npm test
'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM, VirtualConsole } = require('jsdom');

const CONTENT_JS = fs.readFileSync(path.join(__dirname, '..', 'extensions', 'iar-autologin', 'content.js'), 'utf8');

// Load `html` into a fresh jsdom page and run content.js the way Chromium
// would (after config.js). Returns the window plus captured console output.
function load(html, { config = { username: 'kiosk-user', password: 'p&ss"word' }, session = null, before = null } = {}) {
  const logs = [];
  const virtualConsole = new VirtualConsole();
  for (const level of ['info', 'warn', 'error']) {
    virtualConsole.on(level, (...args) => logs.push({ level, text: args.join(' ') }));
  }
  const dom = new JSDOM(`<!DOCTYPE html><html><body>${html}</body></html>`, {
    url: 'https://dashboard.iamresponding.com/',
    runScripts: 'outside-only',
    virtualConsole,
  });
  const { window } = dom;
  if (session) {
    window.sessionStorage.setItem('iarKioskLogin', JSON.stringify(session));
  }
  window.IAR_KIOSK_CONFIG = config;
  if (before) {
    before(window);
  }
  window.eval(CONTENT_JS);
  return { window, document: window.document, logs };
}

function countClicks(el) {
  const counter = { n: 0 };
  el.addEventListener('click', () => counter.n++);
  return counter;
}

// MutationObserver callbacks are microtasks; let them run.
const settle = () => new Promise((resolve) => setImmediate(resolve));

// ------------------------------------------------------------ cookie banner

test('clicks #rcc-confirm-button that is added after load, exactly once', async () => {
  const { document } = load('<main id="app"></main>');
  const banner = document.createElement('div');
  banner.className = 'CookieConsent';
  banner.innerHTML = '<button id="rcc-confirm-button">Accept</button>';
  const clicks = countClicks(banner.querySelector('button'));
  document.getElementById('app').append(banner);
  await settle();
  assert.equal(clicks.n, 1);

  // Further DOM changes must not click it again.
  document.getElementById('app').append(document.createElement('p'));
  document.getElementById('app').append(document.createElement('p'));
  await settle();
  assert.equal(clicks.n, 1);
});

test('clicks #rcc-confirm-button that is present at load, exactly once', async () => {
  let clicks;
  const { document } = load('<div class="CookieConsent"><button id="rcc-confirm-button">I understand</button></div>', {
    before: (window) => {
      clicks = countClicks(window.document.getElementById('rcc-confirm-button'));
    },
  });
  assert.equal(clicks.n, 1);
  document.body.append(document.createElement('p'));
  await settle();
  assert.equal(clicks.n, 1);
});

test('does NOT click a generic "I agree" button outside any consent container', async () => {
  const { document } = load('<main id="app"></main>');
  // <body> gets a cookie-ish class to prove the ancestor walk stops before <body>.
  document.body.className = 'cookies-enabled';
  const dialog = document.createElement('div');
  dialog.className = 'modal terms-dialog';
  dialog.innerHTML = '<p>Respond to this call?</p><button>I agree</button>';
  const clicks = countClicks(dialog.querySelector('button'));
  document.getElementById('app').append(dialog);
  await settle();
  assert.equal(clicks.n, 0);
});

test('falls back to an "Accept" button inside a cookie/consent container', async () => {
  const { document } = load('<main id="app"></main>');
  const banner = document.createElement('div');
  banner.id = 'gdpr-banner';
  banner.innerHTML = '<div class="actions"><button>Do not accept</button><button>Accept all</button></div>';
  const [decline, accept] = banner.querySelectorAll('button');
  const declineClicks = countClicks(decline);
  const acceptClicks = countClicks(accept);
  document.getElementById('app').append(banner);
  await settle();
  assert.equal(acceptClicks.n, 1);
  assert.equal(declineClicks.n, 0);
});

// -------------------------------------------------------------------- login

const LOGIN_FORM = `
  <form id="login">
    <input type="text" name="Username" id="username">
    <input type="password" name="Password" id="password">
    <button type="submit">Log In</button>
  </form>`;

function watchSubmits(document) {
  const counter = { n: 0 };
  document.addEventListener('submit', (e) => {
    e.preventDefault();
    counter.n++;
  });
  return counter;
}

test('fills the login form and submits once', async () => {
  const { document, window } = load('<main id="app"></main>');
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = LOGIN_FORM;
  await settle();
  assert.equal(document.getElementById('username').value, 'kiosk-user');
  assert.equal(document.getElementById('password').value, 'p&ss"word');
  assert.equal(submits.n, 1);

  // The form staying on screen (e.g. an error message) must not trigger a loop.
  document.getElementById('app').append(document.createElement('p'));
  await settle();
  assert.equal(submits.n, 1);

  const state = JSON.parse(window.sessionStorage.getItem('iarKioskLogin'));
  assert.equal(state.failures, 0);
});

test('retries once when the login form comes back right after a submit', async () => {
  const { document, window } = load('<main id="app"></main>', { session: { submittedAt: Date.now() - 5000, failures: 0 } });
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = LOGIN_FORM;
  await settle();
  assert.equal(submits.n, 1);
  assert.equal(JSON.parse(window.sessionStorage.getItem('iarKioskLogin')).failures, 1);
});

test('stops after two failed logins and logs an error', async () => {
  const { document, window, logs } = load('<main id="app"></main>', { session: { submittedAt: Date.now() - 5000, failures: 1 } });
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = LOGIN_FORM;
  await settle();
  assert.equal(submits.n, 0);
  assert.equal(document.getElementById('password').value, '');
  assert.equal(JSON.parse(window.sessionStorage.getItem('iarKioskLogin')).stopped, true);
  assert.ok(logs.some((l) => l.level === 'error' && /login failed 2 times/.test(l.text)));
});

test('a login long after the previous one (session expiry) is not counted as a failure', async () => {
  const { document, window } = load('<main id="app"></main>', { session: { submittedAt: Date.now() - 60 * 60 * 1000, failures: 1 } });
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = LOGIN_FORM;
  await settle();
  assert.equal(submits.n, 1);
  assert.equal(JSON.parse(window.sessionStorage.getItem('iarKioskLogin')).failures, 0);
});

test('does nothing without credentials', async () => {
  const { document, logs } = load('<main id="app"></main>', { config: { username: '', password: '' } });
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = LOGIN_FORM;
  await settle();
  assert.equal(submits.n, 0);
  assert.ok(logs.some((l) => l.level === 'warn'));
});

// Structure of the real IAmResponding member login (auth.iamresponding.com/login/member).
const IAR_MEMBER_FORM = `
  <form class="iar-form__form" action="/login/member" method="post" novalidate>
    <input type="hidden" id="Input_ReturnUrl" name="Input.ReturnUrl" value="/connect/authorize">
    <input type="text" autocomplete="agency" required id="Input_Agency" name="Input.Agency" value="">
    <input type="text" autocomplete="username" required id="Input_Username" name="Input.Username" value="">
    <input type="password" autocomplete="current-password" required id="Input_Password" name="Input.Password">
    <button class="btn" name="Input.button" value="login" type="submit">Log in</button>
  </form>`;

test('fills agency, username and password on the IAR member login form', async () => {
  const { document } = load('<main id="app"></main>', { config: { agency: 'AGENCY1', username: 'kiosk-user', password: 'p&ss"word' } });
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = IAR_MEMBER_FORM;
  await settle();
  assert.equal(document.getElementById('Input_Agency').value, 'AGENCY1');
  assert.equal(document.getElementById('Input_Username').value, 'kiosk-user');
  assert.equal(document.getElementById('Input_Password').value, 'p&ss"word');
  assert.equal(submits.n, 1);
});

test('does not submit the IAR form when IAR_AGENCY is missing, and says so', async () => {
  const { document, window, logs } = load('<main id="app"></main>');
  const submits = watchSubmits(document);
  document.getElementById('app').innerHTML = IAR_MEMBER_FORM;
  await settle();
  assert.equal(submits.n, 0);
  assert.equal(document.getElementById('Input_Username').value, '');
  assert.equal(window.sessionStorage.getItem('iarKioskLogin'), null, 'no failed attempt recorded');
  assert.ok(logs.some((l) => l.level === 'warn' && /IAR_AGENCY/.test(l.text)));
});

// ---------------------------------------------------------------- pointer

test('hides the mouse pointer until it moves, and again 3 s after it stops', () => {
  const timers = [];
  const { window, document } = load('<main id="app"></main>', {
    before(w) {
      w.setTimeout = (fn, ms) => timers.push({ fn, ms }) && timers.length;
      w.clearTimeout = (id) => id && (timers[id - 1].fn = null);
    },
  });
  const idle = () => document.documentElement.classList.contains('iar-kiosk-pointer-idle');
  assert.ok(idle(), 'hidden at start');

  window.dispatchEvent(new window.MouseEvent('mousemove'));
  assert.ok(!idle(), 'shown while moving');
  window.dispatchEvent(new window.MouseEvent('mousemove'));
  assert.equal(timers.filter((t) => t.fn).length, 1, 'each move restarts the timeout');

  const pending = timers.find((t) => t.fn);
  assert.equal(pending.ms, 3000);
  pending.fn();
  assert.ok(idle(), 'hidden again after the timeout');
});

test('kiosk.css hides the cursor only while idle', () => {
  const css = fs.readFileSync(path.join(__dirname, '..', 'extensions', 'iar-autologin', 'kiosk.css'), 'utf8');
  assert.match(css, /html\.iar-kiosk-pointer-idle,html\.iar-kiosk-pointer-idle \*\{cursor:none!important\}/);
});
