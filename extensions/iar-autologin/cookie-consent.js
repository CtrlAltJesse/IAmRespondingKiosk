// Auto-dismiss cookie/consent banners so the kiosk never sits stuck waiting
// on a click that will never come. This script only looks for consent-banner
// buttons and clicks them -- it never touches login forms, fields, or
// credentials. Persistent login is handled separately by Chromium's
// --user-data-dir profile (see install.sh), which keeps the session cookie
// across reboots.
//
// SELECTORS ships with the known IAmResponding banner button
// (#rcc-confirm-button, from react-cookie-consent) already included. If IAR
// changes their banner, open devtools on the live dashboard once and add the
// new button's selector to the list.

const SELECTORS = [
  '#rcc-confirm-button', // IAmResponding's banner (react-cookie-consent)
  '#cookie-accept',
  '.cookie-consent-accept',
  'button[aria-label="Accept cookies"]',
];

const TEXT_FALLBACKS = ['accept', 'accept all', 'agree', 'i agree', 'got it', 'ok', 'i understand'];

// The text fallback only fires inside something that looks like a consent
// banner. Without this guard, any unrelated "OK"/"Accept" button on the
// dashboard (e.g. a confirmation dialog) would get auto-clicked.
const CONSENT_CONTAINER = /cookie|consent|gdpr|privacy|rcc-|cc-window|cc-banner/i;

function inConsentContainer(el) {
  let node = el;
  for (let depth = 0; node && node !== document.documentElement && depth < 8; depth++) {
    const idAndClass = `${node.id || ''} ${typeof node.className === 'string' ? node.className : ''}`;
    if (CONSENT_CONTAINER.test(idAndClass)) {
      return true;
    }
    node = node.parentElement;
  }
  return false;
}

// Click each element at most once, ever (guards against re-entry from the
// MutationObserver firing while a click is still being processed).
function clickOnce(el) {
  if (el.dataset.iarKioskClicked) {
    return false;
  }
  el.dataset.iarKioskClicked = 'true';
  el.click();
  return true;
}

function clickIfFound() {
  for (const selector of SELECTORS) {
    const el = document.querySelector(selector);
    if (el && clickOnce(el)) {
      return true;
    }
  }

  const candidates = document.querySelectorAll('button, a');
  for (const el of candidates) {
    const text = (el.textContent || '').trim().toLowerCase();
    if (TEXT_FALLBACKS.includes(text) && inConsentContainer(el) && clickOnce(el)) {
      return true;
    }
  }

  return false;
}

if (!clickIfFound()) {
  // The banner may render after an initial delay (analytics/consent scripts
  // loading async), so watch for it briefly instead of giving up immediately.
  const observer = new MutationObserver(() => {
    if (clickIfFound()) {
      observer.disconnect();
    }
  });
  observer.observe(document.body, { childList: true, subtree: true });
  setTimeout(() => observer.disconnect(), 30000);
}
