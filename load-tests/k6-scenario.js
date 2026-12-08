// Scénario de charge k6 sur le Webmail Traceon (Phase 4) : connexion, lecture, notes, envoi d'un mail.
// Cible : uniquement le conteneur local (127.0.0.1:8080).
//
// Usage :  k6 run -e ALICE_PASSWORD=... load-tests/k6-scenario.js                 (trafic normal)
//          k6 run -e ALICE_PASSWORD=... -e PROFILE=forte load-tests/k6-scenario.js (charge forte)
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE = 'http://127.0.0.1:8080';
const USER = 'alice@traceon.local';
const PASS = __ENV.ALICE_PASSWORD;
const DEST = 'bob@traceon.local';

const PROFILES = {
  // trafic normal : 5 utilisatrices simultanées pendant 2 minutes (sert à calibrer les seuils)
  normale: { stages: [{ duration: '20s', target: 5 }, { duration: '1m30s', target: 5 }, { duration: '10s', target: 0 }] },
  // charge forte : 40 utilisatrices simultanées, sans pause, pour faire monter latence et CPU
  forte:   { stages: [{ duration: '20s', target: 40 }, { duration: '2m', target: 40 }, { duration: '10s', target: 0 }] },
};
const PROFILE = __ENV.PROFILE || 'normale';
export const options = {
  ...PROFILES[PROFILE],
  noCookiesReset: true,   // garder la session Roundcube d'une itération à l'autre (sinon k6 vide les cookies)
  thresholds: { http_req_failed: ['rate<0.05'], checks: ['rate>0.95'] },
};

const between = (s, a, b) => { const i = s.indexOf(a); if (i < 0) return ''; const j = s.indexOf(b, i + a.length); return s.substring(i + a.length, j); };
let logged = false;   // une connexion par utilisatrice virtuelle (cookies gardés par k6)
let token = '';

function login() {
  const page = http.get(`${BASE}/?_task=login`, { tags: { etape: 'connexion' } });
  const t = between(page.body, 'name="_token" value="', '"');
  const res = http.post(`${BASE}/?_task=login`, { _token: t, _task: 'login', _action: 'login', _user: USER, _pass: PASS },
                        { redirects: 0, tags: { etape: 'connexion' } });
  logged = check(res, { 'connexion acceptée (302)': (r) => r.status === 302 });
}

export default function () {
  if (!PASS) throw new Error('ALICE_PASSWORD manquant (-e ALICE_PASSWORD=...)');
  if (!logged) login();

  // Lecture : boîte de réception, puis liste des messages (appel AJAX de Roundcube)
  const inbox = http.get(`${BASE}/?_task=mail&_mbox=INBOX`, { tags: { etape: 'lecture' } });
  token = between(inbox.body, '"request_token":"', '"') || token;
  const list = http.get(`${BASE}/?_task=mail&_action=list&_mbox=INBOX&_remote=1`,
                        { headers: { 'X-Roundcube-Request': token }, tags: { etape: 'lecture' } });
  check(list, { 'liste des messages (200)': (r) => r.status === 200 });

  // Page Notes du plugin, avec une recherche
  const notes = http.get(`${BASE}/?_task=notes&_search=traceon`, { tags: { etape: 'notes' } });
  check(notes, { 'page Notes affichée (session active)': (r) => r.status === 200 && r.body.includes('tn-table') });

  // Envoi d'un mail une itération sur 5 (rédaction puis envoi)
  if (Math.random() < Number(__ENV.SEND_RATE || (PROFILE === 'forte' ? 0.05 : 0.2))) {
    const compose = http.get(`${BASE}/?_task=mail&_action=compose`, { tags: { etape: 'envoi' } });
    const id = (compose.url.match(/_id=([^&]+)/) || [])[1];
    const rtok = between(compose.body, '"request_token":"', '"');
    const from = (compose.body.match(/<select name="_from"[\s\S]{0,400}?option value="(\d+)"/) || [])[1];
    const sent = http.post(`${BASE}/?_task=mail&_action=send`, {
      _token: rtok, _task: 'mail', _action: 'send', _id: id, _from: from, _to: DEST,
      _subject: `k6 ${PROFILE} ${Date.now()}`, _message: 'Mail envoyé par le test de charge k6.',
      _is_html: '0', _framed: '1', _draft: '', _store_target: '',
    }, { tags: { etape: 'envoi' } });
    if (!check(sent, { 'mail envoyé': (r) => r.body.includes('sent_successfully') }) && __ENV.DEBUG) console.log(sent.status, (sent.body || '').substring(0, 400));
  }

  if (PROFILE !== 'forte') sleep(1 + Math.random() * 2);   // temps de lecture d'une vraie utilisatrice
}
