// IAR kiosk helper. Runs on https://*.iamresponding.com/* after config.js.
// Lite version: scripts/lite-session.sh injects it into every page, with the
// credentials kept in a closure rather than on the page's window object.
//
//  1. Accepts the cookie banner once (#rcc-confirm-button, else a guarded
//     text fallback inside a cookie/consent container).
//  2. Fills the login form (agency, username, password) and submits it once
//     per page. After two failed logins it stops until the browser restarts, so
//     a wrong password can never lock the account out.
//  3. Hides the mouse pointer after a few seconds without movement.
//
// The banner and login are driven by one MutationObserver; the only timer is
// the pointer's idle timeout.
(() => {
  'use strict';

  const LOG = '[iar-kiosk]';
  const cfg = globalThis.IAR_KIOSK_CONFIG || {};

  // ---------------------------------------------------------------- cookies
  const CONSENT_CONTAINER = /cookie|consent|gdpr|rcc-/i;
  const ACCEPT_TEXT = /\b(accept|agree)\b/i;
  const DECLINE_TEXT = /\b(not|don'?t|do not|reject|decline|disagree)\b/i;

  let cookieDone = false;

  function inConsentContainer(el) {
    // Stop before <body>/<html>: a site-wide class such as "cookies-enabled"
    // on <body> must not turn every "Accept" button into a banner button.
    for (let n = el.parentElement; n && n !== document.body && n !== document.documentElement; n = n.parentElement) {
      if (CONSENT_CONTAINER.test(`${n.id || ''} ${n.getAttribute('class') || ''}`)) {
        return true;
      }
    }
    return false;
  }

  function findCookieButton() {
    const primary = document.getElementById('rcc-confirm-button');
    if (primary) {
      return primary;
    }
    const candidates = document.querySelectorAll('button, [role="button"], input[type="button"], input[type="submit"], a');
    for (const el of candidates) {
      const text = (el.textContent || el.value || '').trim();
      if (text.length <= 40 && ACCEPT_TEXT.test(text) && !DECLINE_TEXT.test(text) && inConsentContainer(el)) {
        return el;
      }
    }
    return null;
  }

  function handleCookieBanner() {
    if (cookieDone) {
      return;
    }
    const btn = findCookieButton();
    if (!btn) {
      return;
    }
    cookieDone = true;
    btn.click();
    console.info(LOG, 'accepted cookie banner', btn.id ? `#${btn.id}` : '(text fallback)');
  }

  // ------------------------------------------------------------------ login
  const STATE_KEY = 'iarKioskLogin';
  const MAX_FAILURES = 2;
  // If the login form comes back this soon after we submitted, the login failed.
  const FAILURE_WINDOW_MS = 2 * 60 * 1000;

  let loginHandled = false; // at most one submit per page load

  function loadState() {
    try {
      return JSON.parse(sessionStorage.getItem(STATE_KEY)) || {};
    } catch (e) {
      return {};
    }
  }

  function saveState(state) {
    try {
      sessionStorage.setItem(STATE_KEY, JSON.stringify(state));
    } catch (e) {
      // Storage unavailable: the per-page guard still prevents loops.
    }
  }

  function usable(input) {
    return !input.disabled && !input.readOnly && !input.closest('[hidden], [aria-hidden="true"]');
  }

  function findLoginFields() {
    const pass = Array.from(document.querySelectorAll('input[type="password"]')).find(usable);
    if (!pass) {
      return null;
    }
    const scope = pass.form || document;
    const texts = Array.from(scope.querySelectorAll('input:not([type]), input[type="text"], input[type="email"]')).filter(usable);
    // IAmResponding's member login also asks for the agency login name.
    const agency = texts.find((i) => /agency/i.test(`${i.getAttribute('autocomplete') || ''} ${i.name} ${i.id}`)) || null;
    const others = texts.filter((i) => i !== agency);
    const user =
      others.find((i) => i.getAttribute('autocomplete') === 'username') ||
      others.find((i) => /user|email|login/i.test(`${i.name} ${i.id}`)) ||
      // Otherwise: the last text field before the password field.
      others.filter((i) => i.compareDocumentPosition(pass) & Node.DOCUMENT_POSITION_FOLLOWING).pop();
    return user ? { agency, user, pass, form: pass.form } : null;
  }

  function setValue(input, value) {
    input.focus();
    input.value = value;
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  }

  function submit(form) {
    const scope = form || document;
    const button =
      scope.querySelector('button[type="submit"], input[type="submit"]') ||
      Array.from(scope.querySelectorAll('button')).find((b) => /\b(log ?in|sign ?in|submit)\b/i.test(b.textContent));
    if (button) {
      button.click();
    } else if (form) {
      form.requestSubmit();
    }
  }

  function handleLogin() {
    if (loginHandled) {
      return;
    }
    const fields = findLoginFields();
    if (!fields) {
      return;
    }
    loginHandled = true;

    const missing = [
      fields.agency && !cfg.agency && 'IAR_AGENCY',
      !cfg.username && 'IAR_USER',
      !cfg.password && 'IAR_PASS'
    ].filter(Boolean);
    if (missing.length) {
      console.warn(LOG, `login form found but ${missing.join(', ')} not set in /etc/iar-kiosk/kiosk.conf`);
      return;
    }

    const state = loadState();
    if (state.stopped) {
      return;
    }
    const now = Date.now();
    const lastWasRecent = typeof state.submittedAt === 'number' && now - state.submittedAt < FAILURE_WINDOW_MS;
    const failures = lastWasRecent ? (state.failures || 0) + 1 : 0;

    if (failures >= MAX_FAILURES) {
      saveState({ stopped: true, failures });
      console.error(
        LOG,
        `login failed ${failures} times; not retrying until the kiosk restarts. ` +
          'Check IAR_AGENCY / IAR_USER / IAR_PASS in /etc/iar-kiosk/kiosk.conf, then: sudo systemctl restart iar-kiosk'
      );
      return;
    }

    saveState({ submittedAt: now, failures });
    if (fields.agency) {
      setValue(fields.agency, cfg.agency);
    }
    setValue(fields.user, cfg.username);
    setValue(fields.pass, cfg.password);
    console.info(LOG, failures ? 'retrying login once' : 'submitting login');
    submit(fields.form);
  }

  // ---------------------------------------------------------------- pointer
  // kiosk.css sets cursor:none while <html> has this class. The pointer is
  // hidden from the start and shows again only while the mouse is moving.
  const IDLE_CLASS = 'iar-kiosk-pointer-idle';
  const POINTER_IDLE_MS = 3000;
  let idleTimer = 0;

  function pointerIdle() {
    document.documentElement.classList.add(IDLE_CLASS);
  }

  function pointerMoved() {
    document.documentElement.classList.remove(IDLE_CLASS);
    clearTimeout(idleTimer);
    idleTimer = setTimeout(pointerIdle, POINTER_IDLE_MS);
  }

  pointerIdle();
  for (const type of ['mousemove', 'mousedown', 'wheel', 'touchstart']) {
    window.addEventListener(type, pointerMoved, { capture: true, passive: true });
  }

  // ------------------------------------------------------------------- main
  function check() {
    handleCookieBanner();
    handleLogin();
  }

  check();
  new MutationObserver(check).observe(document.documentElement, { childList: true, subtree: true });
})();
