import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { desktopCalendarCommand, calendarService } from '../lib/workspace/richbrief.js';
import { outlookManager } from '../lib/workspace/richbrief-microsoft.js';
import { memorySecretBackend } from '../lib/workspace/keychain.js';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'outlook-'));
const clientFile = path.join(root, 'RichBriefMicrosoft.json');
const clientId = '11111111-1111-4111-8111-111111111111';
fs.writeFileSync(clientFile, JSON.stringify({ clientId }));
const account = 'alex@example.org';
try {
  for (const mode of ['read','manage','excess','missing','denied']) {
    const zone = path.join(root, mode);
    const backend = memorySecretBackend();
    const manageEvents = mode === 'manage';
    const permission = manageEvents ? 'Calendars.ReadWrite' : 'Calendars.Read';
    let callback, consent, refresh, calls = [];
    const openBrowser = async url => {
      consent = new URL(url);
      const q = consent.searchParams;
      const target = new URL(q.get('redirect_uri'));
      target.searchParams.set('state',q.get('state'));
      if (mode === 'denied') target.searchParams.set('error','access_denied');
      else target.searchParams.set('code','test');
      callback = fetch(target).then(r => r.text());
      return true;
    };
    const http = async (url, init) => {
      const u = new URL(url);
      calls.push(u.pathname);
      if (u.hostname === 'login.microsoftonline.com') {
        const form = new URLSearchParams(init.body);
        refresh = form.get('grant_type');
        calls.push(form.get('scope'));
        assert.equal(form.has('client_secret'),false);
        return Response.json({access_token:'access',refresh_token:'refresh',expires_in:3600,
          scope:mode === 'excess' ? 'Calendars.ReadWrite' : 'https://graph.microsoft.com/' + permission});
      }
      assert.equal(u.hostname,'graph.microsoft.com');
      assert.equal(new Headers(init.headers).get('authorization'),'Bearer access');
      const id = 'primary-id';
      if (u.pathname === '/v1.0/me/calendar') return Response.json({ id, owner: mode === 'missing' ? {} : { address: account } });
      if (u.pathname === '/v1.0/me/calendars') return Response.json({value:[{id,isDefaultCalendar:true}]});
      if (u.pathname.endsWith('/calendarView/delta')) return Response.json({value:[],
        '@odata.deltaLink': 'https://graph.microsoft.com'+u.pathname+'?$deltatoken=abc'});
      throw Error(u.pathname);
    };
    const opts = {zone,backend,http,openBrowser,clientFile,vendor:'microsoft',manageEvents,timeoutMs:2000};
    const result = await desktopCalendarCommand({...opts,connect:true});
    assert.equal(consent?.pathname,'/common/oauth2/v2.0/authorize');
    assert.equal(consent.searchParams.get('code_challenge_method'),'S256');
    assert.equal(consent.searchParams.get('scope'),permission+' offline_access');
    const page = await callback;
    assert.match(page,/Microsoft/);
    assert.doesNotMatch(page,/Google/);
    if (mode === 'excess' || mode === 'denied' || mode === 'missing') {
      assert.equal(result.stage,mode === 'missing' ? 'failed' : 'denied');
      assert.equal(fs.existsSync(path.join(zone,'_oauth_client_microsoft.json')),false);
      continue;
    }
    assert.equal(result.stage,'ready',JSON.stringify({result,calls}));
    assert.equal(result.account,account);
    assert.equal(result.canEdit,manageEvents);
    assert.equal(result.calendarInstances.length,1);
    const tm = outlookManager({backend,service:calendarService(zone),clientId,account,http});
    tm.save({...tm.load(),accessTokenExpiresAt:1});
    const again = await desktopCalendarCommand(opts);
    assert.equal(again.stage,'ready',JSON.stringify({again,calls}));
    assert.equal(refresh,'refresh_token');
    assert.equal(calls.filter(x=>x===permission+' offline_access').length,2);
    assert.equal((await desktopCalendarCommand({...opts,vendor:'google'})).stage,'failed');
  }
  console.log('Outlook consent, permissions, calendar identity, initial sync and refresh passed');
} finally { fs.rmSync(root,{recursive:true,force:true}); }
