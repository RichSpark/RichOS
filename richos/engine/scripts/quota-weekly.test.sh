#!/usr/bin/env bash
# Covers quota_weekly.py, quota_watch.py, pause_protocol.py and quota-reset.sh delegation.
# Shared weekly policy integration. Fake redemption only; never real credentials.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# The app's state is never read from a test unless a case sets it (a test must not read the
# LIVE claude-quota.json; richos-hq follow-ups.md 7fed0bef, R3).
unset RICHOS_APP_STATE
# Nor the account of the session running the test (a work session of the app sets it).
unset RICHOS_CLAUDE_ACCOUNT
PYTHONPATH="$HERE/lib${PYTHONPATH:+:$PYTHONPATH}" python3 - <<'PY'
import contextlib, io, json, types, unittest
from unittest.mock import patch
import quota_weekly as weekly
import quota_watch as watcher
import pause_protocol

NOW = 1800000000

def reading(used=99, five=10, until=NOW + 3600):
    return {'state':'ok','used':five,'resets_at':until,'ended':until <= NOW,'age':0,
            'why':'','windows':[{'id':'seven_day','label':'Weekly','used':used,'resets_at':NOW+86400}]}

def workers(working=None, held=None, paused=None):
    return {'known':True,'working':working or [],'quota_paused':paused or [],
            'weekly_paused':held or [],'other_paused':[], 'session':'fixture'}

class Recorder(watcher.Out):
    """The real Out, also keeping (kind, the poll's clock) of every wake."""
    def __init__(self,*a,**k):
        super().__init__(*a,**k); self.woken=[]
    def wake(self,kind,text,now):
        self.woken.append((kind,now))
        return super().wake(kind,text,now)

def run_polls(readings,worker_rows,polls,args=None,out_cls=None,reset_answers=None):
    """Run the real poll loop for `polls` polls. The clock advances one poll (300 s) per sleep; a
    reading that is an Exception is raised from read_source. Returns the Out it wrote to."""
    out_cls=out_cls or watcher.Out
    args=args or types.SimpleNamespace(threshold=93,threshold_problem='',config='',until_reset=False,
        engine_root='fixture',poll=300,stale=300,command='watch')
    out=out_cls(lines=io.StringIO(),events=io.StringIO())
    naps=[0]
    class Done(BaseException): pass
    def nap(_seconds):
        naps[0]+=1
        if naps[0]>=polls: raise Done
    def read(_a,_now):
        r=readings[min(naps[0],len(readings)-1)]
        if isinstance(r,Exception): raise r
        return dict(r)
    def who(_engine):
        return worker_rows[min(naps[0],len(worker_rows)-1)]
    def reset(*_args):
        return reset_answers[min(naps[0], len(reset_answers)-1)] if reset_answers else {'error':'no offer'}
    with patch.object(watcher,'read_source',side_effect=read),patch.object(watcher,'workers',side_effect=who), \
        patch.object(watcher.time,'time',side_effect=lambda:NOW+300*naps[0]),patch.object(watcher.time,'sleep',side_effect=nap), \
        patch.object(weekly,'reset_tick',side_effect=reset):
        try:
            watcher.poll_loop(args,out)
        except Done:
            return out
    raise AssertionError('the poll loop returned before its polls were done')

class Weekly(unittest.TestCase):
    def test_projection_uses_the_shared_deadline_at_fast_and_slow_paces(self):
        a = watcher.speed_settings(types.SimpleNamespace(threshold=93, poll=300, stale=300))
        for used, speed, seconds, five_crosses, week_crosses in [
            (95.0, 0.001, 300, True, False), (98.9, 0.003, 300, True, True),
            (95.0, 0.04, 60, True, True), (88.0, 0.04, 60, False, False),
        ]:
            r = {**reading(used, used), 'source': 'get_usage', 'taken_at': NOW,
                 'provider_next_at': (NOW + seconds) * 1000, 'provider_interval_ms': seconds * 1000,
                 'provider_speeds': {'five_hour': speed, 'seven_day': speed}}
            point = watcher.five_pause_point(a, r, NOW)
            week_point = watcher.provider_pause_point(a, r, r['windows'][0], NOW)
            self.assertEqual(used >= point, five_crosses, (used, point))
            self.assertEqual(used >= week_point, week_crosses, (used, week_point))
            self.assertLess(point, 100)
            self.assertLess(week_point, 100)
        r['provider_refused'] = 'stand-in refusal'
        self.assertIsNone(watcher.provider_pause_point(a, r, r['windows'][0], NOW))

    def test_five_hour_pause_leaves_room_for_resumed_or_faster_work(self):
        for samples in ([90, 92, 94, 96, 96, 96, 100], [90, 92, 94, 96, 100]):
            readings = []
            for i, used in enumerate(samples):
                taken = NOW + i * 300
                rate = (used - samples[i - 1]) / 300 if i else 0
                readings.append({**reading(50, used), 'source': 'get_usage', 'taken_at': taken,
                                 'provider_next_at': (taken + 300) * 1000,
                                 'provider_speeds': {'five_hour': rate}})
            out = run_polls(readings, [workers(['first', 'second', 'third'])], len(samples), out_cls=Recorder)
            self.assertIn(('THRESHOLD', NOW + 600), out.woken)

    def test_a_whole_weekly_tick_preserves_99_and_weekly_release_allows_five_hour_wakes(self):
        def provider(i, week, five, speed):
            taken = NOW + i * 300
            return {**reading(week, five), 'source': 'get_usage', 'taken_at': taken,
                    'provider_next_at': (taken + 300) * 1000,
                    'provider_speeds': {'seven_day': speed}}
        out = run_polls([provider(0, 98, 60, 1 / 300), provider(1, 98, 95, 0)],
                        [workers(['first']), workers(['second'], held=['first'])], 2, out_cls=Recorder)
        self.assertNotIn(('WEEKLY-THRESHOLD', NOW), out.woken)
        self.assertIn(('THRESHOLD', NOW + 300), out.woken)
        self.assertNotIn(('WEEKLY-RELEASE', NOW + 300), out.woken)

    def test_all_reported_windows_and_provider_names(self):
        windows = weekly.windows({'five_hour':{'utilization':14,'resets_at':'2099-01-01T00:00:00Z'},
            'seven_day':{'utilization':92,'resets_at':'2099-01-02T00:00:00Z'},
            'model_scoped':[{'display_name':'Fable','utilization':8,'resets_at':'2099-01-02T00:00:00Z'}],
            'seven_day_new_model':{'utilization':30,'resets_at':'2099-01-02T00:00:00Z'}},watcher._parse_reset)
        self.assertEqual([w['used'] for w in windows],[14,92,8,30])
        self.assertIn('model:Fable',[w['id'] for w in windows])
    def test_watcher_helper_can_only_tick_never_approve(self):
        fake=types.SimpleNamespace(returncode=0,stdout='{"resets":{"approval":null}}')
        with patch.object(weekly.subprocess,'run',return_value=fake) as run:
            self.assertIsNone(weekly.reset_tick('/engine')['resets']['approval'])
            self.assertEqual(run.call_args.args[0],['/engine/scripts/quota-reset.sh','tick'])
    def test_recovered_answer_updates_the_notice_once_workers_are_paused(self):
        answers = [
            {'actionError':'HTTP 429. Last answer: No weekly reset is on offer, checked 4 h ago.'},
            {'status':'1 weekly reset is on offer (Free reset), checked under a minute ago.'},
            {'status':'1 weekly reset is on offer (Free reset), checked 5 min ago.'},
        ]
        out = run_polls([reading()], [workers(['worker']), workers(held=['worker'])],
                        len(answers), out_cls=Recorder, reset_answers=answers)
        self.assertEqual([kind for kind, _ in out.woken], ['WEEKLY-THRESHOLD','WEEKLY-RESET-STATUS'])
        self.assertIn('HTTP 429', out.events.getvalue())
        self.assertIn('1 weekly reset is on offer', out.events.getvalue())

    def test_fractional_poll_sleeps_through_the_retry_deadline(self):
        started = NOW + .150
        due = NOW + 300.850
        status = {'resets':{'retryAt':int(due * 1000)}}
        with patch.object(watcher.time, 'time', return_value=NOW + .450), \
             patch.object(watcher, '_nap') as nap:
            watcher._sleep_after_poll(started, 300, started + .250, status, {}, None)
        self.assertAlmostEqual(NOW + .450 + nap.call_args.args[0], due, places=6)

    def test_fractional_poll_waits_until_the_provider_slot_opens(self):
        started = NOW + .150
        due = NOW + 300.850
        with patch.object(watcher.time, 'time', return_value=NOW + 1.100), \
             patch.object(watcher, '_nap') as nap:
            watcher._sleep_after_poll(started, 300, started, {},
                                      {'provider_next_at': int(due * 1000)}, None)
        self.assertAlmostEqual(NOW + 1.100 + nap.call_args.args[0], due, places=6)

    def test_a_refusal_updates_the_99_percent_notice_with_the_saved_age_once(self):
        refusal = {**reading(), 'provider_refused': 'Claude Code did not provide a new quota reading',
                   'provider_age': 300}
        out = run_polls([reading(), refusal, {**refusal, 'provider_age': 600}],
                        [workers(['worker'])], 3, out_cls=Recorder)
        self.assertEqual([kind for kind, _ in out.woken], ['WEEKLY-THRESHOLD', 'WEEKLY-RESET-STATUS'])
        self.assertIn('using the saved quota reading from 5 min ago.', out.events.getvalue())
        self.assertIn('Weekly: 99%', out.events.getvalue())

    def test_missing_reset_time_holds_without_guessing_a_date(self):
        r=reading();r['windows'][0]['resets_at']=None
        self.assertTrue(weekly.held(r,NOW))
        r["windows"][0]["resets_at"]=NOW-1
        self.assertTrue(weekly.held(r,NOW), "elapsed reset time alone cannot release a weekly hold")
        pause_protocol.validate_text(pause_protocol.render('weekly-quota',None))
    def test_trigger_is_overall_weekly_not_model_or_five_hour(self):
        for value in (0,92,98.99,99,100):
            r=reading(value,100)
            r['windows'].append({'id':'model:Fable','used':100,'label':'Fable','resets_at':NOW+86400})
            self.assertEqual(weekly.held(r,NOW),value>=99)
    def test_weekly_has_no_twenty_minute_exception(self):
        r=reading();r['windows'][0]['resets_at']=NOW+1
        self.assertTrue(weekly.held(r,NOW))
    def test_unknown_or_stale_cannot_release_weekly_hold(self):
        args=types.SimpleNamespace(stale=300,command='watch')
        for r in ({},reading(20)):
            r['age']=301
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(weekly.handle(args,r,NOW,workers(held=['worker']),{},lambda:'below'),(True,False))
    def test_reset_defers_weekly_release_to_the_five_hour_hold(self):
        args=types.SimpleNamespace(stale=300,command='watch')
        self.assertEqual(weekly.handle(args,reading(0),NOW,workers(held=['worker']),{},lambda:'at-or-above'),(False,False))
        out=io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(weekly.handle(args,reading(0),NOW,workers(held=['worker']),{},lambda:'below'),(False,True))
        self.assertIn('RESUME:',out.getvalue())
    def test_the_weekly_release_prints_the_generated_resume_a_hold_accepts(self):
        args=types.SimpleNamespace(stale=300,command='watch')
        out=io.StringIO()
        with contextlib.redirect_stdout(out):
            weekly.handle(args,reading(0),NOW,workers(held=['worker']),{},lambda:'below')
        lines=out.getvalue().splitlines()
        start=next(i for i,l in enumerate(lines) if l.startswith('RESUME:'))
        end=next(i for i,l in enumerate(lines) if l.startswith(pause_protocol.RESUME_MARKER))
        message='\n'.join(lines[start:end+1])
        self.assertTrue(pause_protocol.is_generated_resume(message),message)
        self.assertEqual(pause_protocol.validate_resume_text(message)['reason'],'weekly-quota')
    def test_standard_weekly_message_is_validated_unchanged(self):
        message=pause_protocol.render('weekly-quota','2026-10-01T09:00:00Z')
        self.assertEqual(pause_protocol.validate_text(message)['reason'],'weekly-quota')
        with self.assertRaises(ValueError):pause_protocol.validate_text(message+'\nStop your processes.')
    def test_watcher_checks_weekly_before_five_hour_release_even_until_reset(self):
        for five_until in (NOW-1,NOW+100):
            for until_reset in (False,True):
                args=types.SimpleNamespace(threshold=93,threshold_problem='',config='',until_reset=until_reset,
                    engine_root='fixture',poll=300,stale=300,command='watch')
                r=reading(99,95,five_until)
                out=io.StringIO()
                # The poll loop never returns on an event (2026-09-28): its
                # first sleep ends this test, after the first poll's output.
                class FirstPollDone(BaseException): pass
                def end(_seconds): raise FirstPollDone
                with patch.object(watcher,'read_source',return_value=r),patch.object(watcher,'workers',return_value=workers(['worker'])), \
                    patch.object(watcher.time,'time',return_value=NOW),patch.object(watcher.time,'sleep',side_effect=end), \
                    patch.object(weekly,'reset_tick',return_value={'error':'no offer'}):
                    with self.assertRaises(FirstPollDone):
                        watcher.poll_loop(args,watcher.Out(lines=out,events=out))
                text=out.getvalue()
                self.assertIn('WEEKLY-QUOTA-THRESHOLD',text)
                self.assertNotIn('RESUME:',text)
                message=text.split('WAIT until the orchestrator',1)[1].split('\n  Summary:',1)[0]
                pause_protocol.validate_text('WAIT until the orchestrator'+message)
    def drive(self,readings,worker_rows,polls,args=None,out_cls=None):
        """Everything run_polls woke the lead with."""
        return run_polls(readings,worker_rows,polls,args,out_cls).events.getvalue()
    def second_window(self,used):
        r=reading(used);r['windows'][0]['resets_at']=NOW+86400+604800
        return r
    def test_a_second_weekly_window_gets_its_own_threshold_event(self):
        # Hunt part 5, P5-16: 99%, reset to 0%, release, then 99% in the NEXT weekly window with the same
        # worker. The dedupe key named the headline and the workers, so the second crossing never woke the lead.
        events=self.drive([reading(99),reading(0),self.second_window(99)],
                          [workers(['worker']),workers(held=['worker']),workers(['worker'])],3)
        self.assertEqual(events.count('WEEKLY-QUOTA-THRESHOLD'),2,events)
        self.assertEqual(events.count('WEEKLY-QUOTA-RELEASE'),1,events)
    def test_the_same_weekly_window_still_wakes_once(self):
        events=self.drive([reading(99),reading(99),reading(99)],[workers(['worker'])],3)
        self.assertEqual(events.count('WEEKLY-QUOTA-THRESHOLD'),1,events)
    def test_repeated_poll_exceptions_tell_the_lead_the_watcher_is_blind(self):
        # Hunt part 5, P5-15: every poll raises; each exception restarted the loop and its blind timers, so the
        # lead was never told. After one poll's worth of consecutive failures it is, once.
        events=self.drive([RuntimeError('boom')],[workers(['worker'])],5)
        self.assertEqual(events.count('QUOTA-UNKNOWN'),1,events)
        self.assertIn('RuntimeError',events)
    def test_a_threshold_notice_that_fails_at_every_poll_still_reaches_the_blind_alarm(self):
        # Hunt part 5, P5-15 (v2 re-check): the quota is READ fine but delivering the threshold notice
        # raises at every poll. The failure count was reset right after the read, so these polls never
        # completed yet never added up to the QUOTA-UNKNOWN alarm. A poll ends an episode only when done.
        class FailingThreshold(watcher.Out):
            def wake(self,kind,*rest,**kw):
                if kind=='THRESHOLD': raise OSError('fixture: the threshold notice could not be written')
                return super().wake(kind,*rest,**kw)
        events=self.drive([reading(5,95)],[workers(['worker'])],5,out_cls=FailingThreshold)
        self.assertEqual(events.count('QUOTA-UNKNOWN'),1,events)
        self.assertIn('OSError',events)
    def test_one_failed_poll_between_good_ones_does_not_wake_the_lead(self):
        events=self.drive([reading(10),RuntimeError('boom'),reading(10),reading(10)],[workers(['worker'])],4)
        self.assertNotIn('QUOTA-UNKNOWN',events)
    def test_unusable_reset_still_pauses(self):
        args=types.SimpleNamespace(stale=300,command='watch')
        for status in ({'error':'unavailable'},{'actionError':'uncertain'},{'resets':{'approval':None}}):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(weekly.handle(args,reading(),NOW,workers(['worker']),status,lambda:'below'),(True,True))

class AppReading(unittest.TestCase):
    """richos-hq follow-ups.md 7fed0bef: for the app, the reading is the app's own of the account in
    use, never a probe and never the status-line file, which hold another account's figures."""
    def setUp(self):
        import tempfile
        self.dir=tempfile.TemporaryDirectory(); self.state=self.dir.name
    def tearDown(self): self.dir.cleanup()
    def publish(self, checked, five=28, week=3, in_use={'id':'2','label':'Work'}):
        view={'windows':[{'id':'five_hour','label':'Five-hour','usedPercent':five,'resetsAt':(NOW+3600)*1000,'durationMs':18000000},
                         {'id':'seven_day','label':'Weekly','usedPercent':week,'resetsAt':(NOW+86400)*1000,'durationMs':604800000}],
              'checkedAt':checked*1000,'state':'fresh','resets':{'weeklyUsed':None},
              'accounts':[{'id':'1','label':'Home','inUse':False,'windows':[{'id':'seven_day','usedPercent':99}]}]}
        if in_use: view['inUse']=in_use
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
    def read(self,session=None):
        a=types.SimpleNamespace(payload='/nonexistent/statusline-payload.json',engine_root='fixture')
        env={'RICHOS_APP_STATE':self.state}
        if session: env['RICHOS_CLAUDE_ACCOUNT']=session
        with patch.dict(watcher.os.environ,env), \
             patch.object(watcher,'read_get_usage',side_effect=AssertionError('probed in the app')), \
             patch.object(watcher,'read_reading',side_effect=AssertionError('read the status line in the app')):
            return watcher.read_source(a,NOW)
    def test_api_credits_do_not_inherit_the_plans_hold(self):
        self.publish(NOW-30, five=100, week=100)
        r=self.read("api-fixture")
        self.assertEqual((r["state"],r["windows"],r["account"]["id"]),("ok",[],"api-fixture"))
        self.assertFalse(weekly.held(r,NOW))
        self.assertEqual(watcher.classify(r,93,300)[0],"below")
    def test_the_in_use_account_is_read_and_named(self):
        self.publish(NOW-30)
        r=self.read()
        self.assertEqual((r['state'],r['used'],r['source']),('ok',28,'the app (account Work)'))
        self.assertEqual(weekly.weekly(r)['used'],3); self.assertEqual(r['age'],30)
        self.assertFalse(weekly.held(r,NOW))
        self.assertEqual(watcher.classify(r,93,300)[0],'below')
    def test_an_old_app_file_names_its_accounts_row_never_account_1_by_default(self):
        # The live file of 2026-10-28 17:14Z had no inUse; defaulting to Account 1 named Home.
        self.publish(NOW-30,in_use=None)
        self.assertEqual(self.read()['source'],'the app (account not named)')
        with open(self.state+'/claude-quota.json') as f: view=json.load(f)
        view['accounts'].append({'id':'2','label':'Work','inUse':True,'windows':[]})
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
        self.assertEqual((self.read()['source'],self.read()['account']['id']),('the app (account Work)','2'))
        view['accounts']=[]; view['firstLabel']='Home'
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
        self.assertEqual((self.read()['source'],self.read()['account']['id']),('the app (account Home)','1'))
    def test_stale_missing_or_unreadable_is_unknown_never_a_probe(self):
        self.publish(NOW-3600)
        self.assertEqual(watcher.classify(self.read(),93,300)[0],'unknown')
        import os; os.remove(self.state+'/claude-quota.json')
        self.assertEqual(self.read()['state'],'missing')
        with open(self.state+'/claude-quota.json','w') as f: f.write('{not json')
        self.assertEqual(self.read()['state'],'malformed')
        self.publish(0)
        self.assertEqual(self.read()['state'],'missing')
    def test_a_session_reads_its_own_accounts_row_during_a_move(self):
        # Second review of fd0e8f9d9 (P2): a blocked Home -> Work move. Home, where Stu's session
        # still runs, is the top level at 95%; a new session runs on Work at 10% and its watcher
        # told the lead to freeze work on Work. Each session reads its own account's row.
        self.publish(NOW-30,five=95,in_use={'id':'1','label':'Home'})
        with open(self.state+'/claude-quota.json') as f: view=json.load(f)
        win=lambda i,used,reset: {'id':i,'label':i,'usedPercent':used,'resetsAt':reset*1000,'durationMs':18000000}
        view['accounts']=[{'id':'1','label':'Home','inUse':True,'windows':view['windows'],'checkedAt':(NOW-30)*1000},
                          {'id':'2','label':'Work','inUse':False,'windows':[win('five_hour',10,NOW+5000),win('seven_day',3,NOW+86400)],
                           'checkedAt':(NOW-60)*1000,'speeds':{'five_hour':1e-6}}]
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
        r=self.read('2')
        self.assertEqual((r['state'],r['used'],r['resets_at'],r['source'],r['account']),
                         ('ok',10,NOW+5000,'the app (account Work)',{'id':'2','label':'Work'}))
        self.assertEqual((r['age'],weekly.weekly(r)['used']),(60,3)); self.assertAlmostEqual(r['speed'],1e-3)
        self.assertEqual(watcher.classify(r,93,300)[0],'below')
        r=self.read('1'); self.assertEqual((r['used'],r['source']),(95,'the app (account Home)'))
        # No session account, or one with no row: the top level, the account the work runs on.
        for session in (None,'9'):
            r=self.read(session); self.assertEqual((r['used'],r['account']['id']),(95,'1'),session)
    def test_the_apps_measured_speed_is_read_in_points_per_second(self):
        self.publish(NOW-30)
        self.assertNotIn('speed',self.read())
        with open(self.state+'/claude-quota.json') as f: view=json.load(f)
        view['speeds']={'five_hour':32/300000,'seven_day':1e-6}
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
        self.assertAlmostEqual(self.read()['speed'],32/300)
    def test_app_watcher_shows_the_primary_accounts_saved_status_at_99(self):
        self.publish(NOW-30)
        with open(self.state+'/claude-quota.json') as f:
            view = json.load(f)
        view['accounts'][0]['windows'][0].update(
            label='Weekly', usedPercent=99, resetsAt=(NOW+86400)*1000)
        view['accounts'][0]['checkedAt'] = (NOW-30)*1000
        saved = {'state':'fresh','status':'1 weekly reset is on offer (Free reset), checked 1 h ago.'}
        view['resets'] = saved
        with open(self.state+'/claude-quota.json','w') as f:
            json.dump(view,f)
        with patch.dict(weekly.os.environ,{'RICHOS_APP_STATE':self.state}), \
             patch.object(weekly.subprocess,'run',side_effect=AssertionError('ticked from the app')):
            primary = self.read('1')
            reset_status = weekly.reset_tick('/engine', primary)
            self.assertEqual(reset_status['status'], saved['status'])
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                weekly.handle(types.SimpleNamespace(stale=300), primary, NOW,
                              workers(['worker']), reset_status, lambda:'below')
            self.assertIn(saved['status'], out.getvalue())
            self.assertNotIn('reset_offers', self.read('2'))

    def test_the_app_never_ticks_the_shared_reset_record(self):
        with patch.dict(weekly.os.environ,{'RICHOS_APP_STATE':self.state}), \
             patch.object(weekly.subprocess,'run',side_effect=AssertionError('ticked from the app')):
            self.assertEqual(weekly.reset_tick('/engine'),{'status':weekly.APP_RUNS_RESET})

class GateAdmission(unittest.TestCase):
    """Second review of d37b1f0de (rv-20261028T184535Z-d37b1f0d-e0d9), blocking finding: an app review
    takes the desktop gate's own decision from the published file and the pause setting beside it
    (quota/gate.rs `admission`), with no terminal entity config. Only a hold holds. The decision is
    the gate's recompute from the published figures, never the published `admission`, which every
    case below sets to the opposite of the gate's answer (second review of 2097df51c)."""
    def setUp(self):
        import tempfile, os
        self.dir=tempfile.TemporaryDirectory(); self.app=self.dir.name
        self.state=os.path.join(self.app,'engine-state'); os.makedirs(self.state)
    def tearDown(self): self.dir.cleanup()
    def publish(self, five=99, five_reset=NOW+4740, week=20, week_reset=NOW+300000, speeds=None, admission=None,
                held_until=None, policy=None, setting=None, checked=NOW-30):
        win=lambda i,used,reset,d: {'id':i,'label':i,'usedPercent':used,'resetsAt':reset*1000,'durationMs':d}
        view={'state':'fresh','refreshIntervalMs':300000,
              'windows':[win('five_hour',five,five_reset,18000000),win('seven_day',week,week_reset,604800000)],
              'checkedAt':None if checked is None else checked*1000,'speeds':speeds or {},
              'policy':policy or {'enabled':True,'pausePercent':93},'admission':admission or {'state':'ready'},
              'heldUntil':held_until,'inUse':{'id':'2','label':'Work'},
              'accounts':[{'id':'1','label':'Home','inUse':False,'windows':[]},{'id':'2','label':'Work','inUse':True,'windows':[]}]}
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
        if setting is not None:
            with open(self.app+'/claude-quota-policy.json','w') as f: json.dump(setting,f)
    def gate(self): return watcher.gate_admission(self.state,NOW)
    def pre_hold(self, speed):
        with open(self.state+'/claude-quota.json') as f: view=json.load(f)
        view['preHold']={'five_hour':speed}
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
    def test_selected_credits_have_no_plan_windows(self):
        from unittest.mock import patch
        import os
        self.publish(five=100, week=100, held_until=(NOW+600)*1000)
        path=self.state+'/claude-quota.json'
        with open(path) as f: view=json.load(f)
        connection={'route':'api-test','enabled':True}
        view['apiCredits']={'selected':'2','connections':{'2':connection}}
        with open(path,'w') as f: json.dump(view,f)
        self.assertFalse(self.gate()['held'])
        self.assertTrue(watcher.gate_admission(self.state,NOW,'2')['held'])
        self.assertFalse(watcher.gate_admission(self.state,NOW,'2',new_review=True)['held'])
        with patch.dict(os.environ, RICHOS_CLAUDE_ACCOUNT='api-test'):
            for body in (json.dumps(view), 'unreadable'):
                with open(path,'w') as f: f.write(body)
                reading=watcher.read_app(self.state,NOW)
                self.assertEqual((reading['state'],reading['windows']),('ok',[]))
                self.assertFalse(watcher.gate_admission(self.state,NOW,'api-test')['held'])
        view['apiCredits']['selected']=None
        with open(path,'w') as f: json.dump(view,f)
        self.assertTrue(self.gate()['held'])

    def test_the_account_in_use_at_its_line_holds_until_its_reset(self):
        self.publish()
        g=self.gate()
        self.assertEqual((g['held'],g['until'],g['account']['id']),(True,NOW+4740,'2'),g)
        self.assertIn('HOLDS work on Work (account 2)',g['line'])
    def test_a_hold_whose_window_has_reset_admits(self):
        self.publish(five_reset=NOW-1,admission={'state':'held','resetsAt':(NOW+4740)*1000})
        self.assertFalse(self.gate()['held'])
    def test_every_account_exhausted_holds_even_with_the_pause_off(self):
        self.publish(five=10,held_until=(NOW+600)*1000,policy={'enabled':False,'pausePercent':93})
        g=self.gate(); self.assertEqual((g['held'],g['until']),(True,NOW+600),g)
    def test_the_published_admission_is_never_the_answer(self):
        # The review's case: weekly 95% at one point a minute. The service published `ready` with a
        # measured 3-minute handoff (its point 96%); the gate, with the 5-minute default, has 94%.
        self.publish(five=10,week=95,speeds={'seven_day':1/60000},admission={'state':'ready'})
        g=self.gate(); self.assertEqual((g['held'],g['until']),(True,NOW+300000),g)
        self.assertIn('handoff point 94%',g['line'])
        # Inside the last 20 minutes the gate still holds (main's staggered release, 2026-10-29): it
        # lets held tool calls out one at a time on a permit, which a review never takes, so a
        # review waits for the reset, even with the published admission `ready`.
        self.publish(five=95,five_reset=NOW+19*60,admission={'state':'ready'})
        g=self.gate(); self.assertEqual((g['held'],g['until']),(True,NOW+19*60),g)
        self.assertIn('under 20 minutes away',g['line'])
        # A weekly hold that has reset leaves a five-hour hold still in force, until ITS reset.
        self.publish(five=96,five_reset=NOW+3600,week=99,week_reset=NOW-1,admission={'state':'held','resetsAt':(NOW-1)*1000})
        g=self.gate(); self.assertEqual((g['held'],g['until']),(True,NOW+3600),g)
    def test_the_speed_before_the_hold_sets_the_point_as_in_the_gate(self):
        # 92% with the held team's flat reading (speed 0) is under the 93% line: admitted. The gate
        # judges the point on the larger of that 0 and the speed before the hold (`preHold`):
        # 0.5 points a minute (8.3e-6/ms) is not fast, 100 - 2.5 = 97.5 leaves the point at 93%,
        # admitted; 12 a minute (2e-4/ms) is fast, checked every minute, 100 - 12 = 88%: held.
        self.publish(five=92,speeds={'five_hour':0})
        self.assertFalse(self.gate()['held'])
        self.publish(five=92,speeds={'five_hour':0}); self.pre_hold(0.5/60000)
        self.assertFalse(self.gate()['held'])
        self.publish(five=92,speeds={'five_hour':0}); self.pre_hold(2e-4)
        g=self.gate(); self.assertEqual((g['held'],g['until']),(True,NOW+4740),g)
        self.assertIn('pause point 88%',g['line'])
    def test_a_review_is_judged_on_its_own_accounts_row(self):
        # During a move the top level is the account being left (Work, 99%), while the review
        # starts on the account in use. With Home's row at 20% the review on Home runs; asked
        # for Work it holds on Work's row; an id with no row is the top level.
        self.publish()
        with open(self.state+'/claude-quota.json') as f: view=json.load(f)
        win=lambda i,used,reset,d: {'id':i,'label':i,'usedPercent':used,'resetsAt':reset*1000,'durationMs':d}
        view['accounts'][0].update(windows=[win('five_hour',20,NOW+4740,18000000)],checkedAt=(NOW-30)*1000,speeds={})
        view['accounts'][1].update(windows=[win('five_hour',99,NOW+4740,18000000)],checkedAt=(NOW-30)*1000,speeds={})
        with open(self.state+'/claude-quota.json','w') as f: json.dump(view,f)
        g=watcher.gate_admission(self.state,NOW,'1')
        self.assertEqual((g['held'],g['account']),(False,{'id':'1','label':'Home'}),g)
        self.assertIn('Home (account 1)',g['line'])
        g=watcher.gate_admission(self.state,NOW,'2')
        self.assertEqual((g['held'],g['until'],g['account']['id']),(True,NOW+4740,'2'),g)
        g=watcher.gate_admission(self.state,NOW,'9')
        self.assertEqual((g['held'],g['account']['id']),(True,'2'),g)
    def test_no_reading_or_an_old_one_below_the_line_admits(self):
        self.publish(checked=None,admission={'state':'held','resetsAt':(NOW+4740)*1000})
        self.assertFalse(self.gate()['held'])
        self.publish(five=50,checked=NOW-3600,admission={'state':'held','resetsAt':(NOW+4740)*1000})
        self.assertFalse(self.gate()['held'])
    def test_the_setting_beside_the_file_wins_as_in_the_gate(self):
        self.publish(setting={'enabled':False,'pausePercent':93})
        self.assertFalse(self.gate()['held'])
        self.publish(five=85,setting={'enabled':True,'pausePercent':80})
        self.assertTrue(self.gate()['held'])
        self.publish(five=85,setting={'enabled':'yes'})   # not a Policy: the published one (93) decides
        self.assertFalse(self.gate()['held'])
    def test_no_file_or_a_broken_one_is_the_gates_unknown_and_admits(self):
        g=self.gate(); self.assertFalse(g['held']); self.assertIn('no usage reading',g['line'])
        with open(self.state+'/claude-quota.json','w') as f: f.write('{not json')
        self.assertFalse(self.gate()['held'])

class AccountSwitch(unittest.TestCase):
    """Second review of d37b1f0de (rv-20261028T184535Z-d37b1f0d-e0d9), finding 2: quota_watch's poll
    loop kept window_end and the notice state of the account it read first. Read Home, switch to
    Work, pause Work at 99%: the release came on Home's reset timer while Work's reset was still
    4,740 s away. Each account's hold follows its own reset."""
    HOME={'id':'1','label':'Home'}; WORK={'id':'2','label':'Work'}
    def on(self,account,five,until):
        r=reading(10,five,until); r['account']=dict(account); r['source']='the app (account %s)'%account['label']
        return r
    def test_after_a_switch_the_release_follows_the_new_accounts_reset(self):
        home_reset=NOW+1800                 # Home's last 20 minutes begin at NOW+600: the poll at NOW+900 is in them
        work_reset=NOW+900+4740             # 4,740 s past that poll, as in the review's fixture
        out=run_polls([self.on(self.HOME,40,home_reset)]+[self.on(self.WORK,99,work_reset)]*16,
                      [workers(['worker']),workers(['worker'])]+[workers(paused=['worker'])]*15,17,out_cls=Recorder)
        kinds=[k for k,_ in out.woken]
        self.assertIn('THRESHOLD',kinds,out.woken)
        releases=[t for k,t in out.woken if k=='RELEASE']
        self.assertEqual(len(releases),1,'one release, on Work\'s timer: %s'%out.woken)
        self.assertTrue(0<work_reset-releases[0]<1200,'released %d s before Work\'s reset: %s'%(work_reset-releases[0],out.woken))
        self.assertNotIn('RESET',kinds,'Home\'s reset is not the end of Work\'s window: %s'%out.woken)
    def test_a_hold_left_on_the_account_switched_from_releases_once_the_new_one_has_room(self):
        out=run_polls([self.on(self.HOME,95,NOW+7200)]*2+[self.on(self.WORK,10,NOW+9000)]*3,
                      [workers(['worker'])]+[workers(paused=['worker'])]*4,5,out_cls=Recorder)
        self.assertEqual([(k,t) for k,t in out.woken if k in('THRESHOLD','RELEASE')],
                         [('THRESHOLD',NOW),('RELEASE',NOW+600)],out.woken)
        self.assertIn('changed from Home to Work',out.events.getvalue())
    def test_an_app_reading_measures_the_speed_as_get_usage_does(self):
        # Second review of 2320ca5ad (P2): 60% -> 92% in 300 s woke FAST and the early pause from
        # get_usage readings and nothing at all from the app's. 32 points per 5 minutes is fast
        # (93% gives 5.8), and 92 + 32/300 x (60 + 60) = 104.8 >= 100: the pause is due now.
        for source in ('get_usage','app'):
            rs=[]
            for five in (60,92):
                r=reading(10,five,NOW+7200)
                if source=='app': r.update(account=dict(self.WORK),source='the app (account Work)')
                else: r['source']='get_usage'
                rs.append(r)
            out=run_polls(rs,[workers(['worker'])]*2,2,out_cls=Recorder)
            self.assertEqual(out.woken,[('FAST',NOW+300),('THRESHOLD',NOW+300)],(source,out.woken))
    def test_the_same_app_reading_read_twice_is_one_point_and_the_apps_speed_counts(self):
        # The app republishes one check until its next: read at two polls it is not a flat stretch.
        r=self.on(self.WORK,60,NOW+7200); r2=dict(r,age=300)
        out=run_polls([r,r2],[workers(['worker'])]*2,2,out_cls=Recorder)
        self.assertEqual(out.woken,[],out.woken)
        # The app measured the rise itself: its speed alone is enough, from the first poll.
        out=run_polls([dict(self.on(self.WORK,92,NOW+7200),speed=32/300)],[workers(['worker'])],1,out_cls=Recorder)
        self.assertEqual(out.woken,[('FAST',NOW),('THRESHOLD',NOW)],out.woken)
    def test_a_switch_to_an_account_at_the_line_keeps_the_hold_and_tells_its_threshold(self):
        out=run_polls([self.on(self.HOME,95,NOW+7200)]+[self.on(self.WORK,96,NOW+9000)]*3,
                      [workers(['worker'])]*4,4,out_cls=Recorder)
        self.assertEqual([k for k,_ in out.woken],['THRESHOLD','THRESHOLD'],out.woken)


def week_only(used=49, source='get_usage', age=0):
    """A reading with no five-hour window: an account Anthropic removed the limit from (2026-10-31),
    as quota_watch.no_five_hour() makes it from get_usage, the status line or the app."""
    r = {'state': '', 'why': '', 'used': None, 'resets_at': None, 'age': age, 'ended': False, 'source': source,
         'windows': [{'id': 'seven_day', 'label': 'Weekly', 'used': used, 'resets_at': NOW + 3 * 86400}]}
    return watcher.no_five_hour(r, NOW)

class NoFiveHour(unittest.TestCase):
    """THE CEO, 2026-10-31: "If no 5-hour-limit data, then don't show/don't handle it." An account
    whose reading has no five-hour window has no five-hour hold or notice and is never UNKNOWN for
    that reason; the weekly limit works exactly as before; with both windows nothing changes."""
    def test_a_weekly_only_reading_is_below_the_five_hour_rule_and_says_no_five_hour_figure(self):
        r = week_only()
        self.assertEqual(watcher.rule_verdict(r, 93, 300, NOW), ('below', ''))
        line = watcher.describe(r, 93, NOW)
        self.assertIn('no five-hour window', line)
        self.assertNotIn('% of the five-hour window', line)
        self.assertIn('Weekly: 49%', line)
        # Old is still old, as for any reading: a refresh keeps the weekly 99% from going unseen.
        self.assertEqual(watcher.rule_verdict(week_only(age=301), 93, 300, NOW)[0], 'unknown')
    def test_polls_on_weekly_only_readings_wake_nobody_while_a_worker_runs(self):
        for source in ('get_usage', 'the status line'):
            out = run_polls([week_only(source=source)] * 3, [workers(['worker'])] * 3, 3, out_cls=Recorder)
            self.assertEqual(out.woken, [], (source, out.woken))
            text = out.lines.getvalue() + out.events.getvalue()
            self.assertNotIn('UNKNOWN', text)
            self.assertNotIn('five-hour window at', text)
    def test_the_weekly_rule_holds_and_releases_with_no_five_hour_window(self):
        out = run_polls([week_only(99)], [workers(['worker'])], 1, out_cls=Recorder)
        self.assertEqual([k for k, _ in out.woken], ['WEEKLY-THRESHOLD'], out.woken)
        # The release asks the five-hour rule too; with no five-hour window it permits work.
        out = run_polls([week_only(10)], [workers(held=['worker'])], 1, out_cls=Recorder)
        self.assertEqual([k for k, _ in out.woken], ['WEEKLY-RELEASE'], out.woken)
    def test_a_five_hour_window_that_disappears_stops_being_handled_from_that_reading_on(self):
        both = reading(40, 95, NOW + 7200)
        both['source'] = 'get_usage'
        out = run_polls([both, week_only(40)], [workers(['worker'])] * 2, 2, out_cls=Recorder)
        self.assertEqual([k for k, _ in out.woken], ['THRESHOLD'], out.woken)
        last = out.lines.getvalue().strip().splitlines()[-1]
        self.assertIn('no five-hour window', last)
    def test_a_five_hour_hold_releases_the_moment_its_window_disappears(self):
        # Second review rv-20261031T192316Z-d2322984-98af: 95% at t=0 paused the worker; at t=300
        # the reading has only the week. The hold releases then, not at the old window's release
        # (t=6300) and reset (t=7200), which are never announced after it.
        both = reading(40, 95, NOW + 7200)
        both['source'] = 'get_usage'
        rows = [workers(['worker']), workers(paused=['worker'])]
        out = run_polls([both, week_only(40)], rows, 25, out_cls=Recorder)
        self.assertEqual([(k, t - NOW) for k, t in out.woken], [('THRESHOLD', 0), ('RELEASE', 300)], out.woken)
        self.assertIn('no longer has a five-hour limit', out.events.getvalue())
        # A weekly hold is not released by it: at 99% of the week the weekly rule still holds.
        out = run_polls([both, week_only(99)], rows, 3, out_cls=Recorder)
        self.assertEqual([k for k, _ in out.woken], ['THRESHOLD', 'WEEKLY-THRESHOLD'], out.woken)
    def test_the_apps_gate_admits_a_weekly_only_reading_as_ready_and_holds_it_at_99(self):
        import os, tempfile
        with tempfile.TemporaryDirectory() as root:
            state = os.path.join(root, 'engine-state'); os.makedirs(state)
            def publish(used):
                with open(os.path.join(state, 'claude-quota.json'), 'w') as fh:
                    json.dump({'state': 'fresh', 'refreshIntervalMs': 300000, 'admission': {'state': 'ready'},
                               'policy': {'enabled': True, 'pausePercent': 93}, 'checkedAt': NOW * 1000 - 1000,
                               'windows': [{'id': 'seven_day', 'label': 'Weekly', 'usedPercent': used,
                                            'resetsAt': (NOW + 86400) * 1000, 'durationMs': 604800000}],
                               'speeds': {}, 'preHold': {}}, fh)
            publish(49)
            got = watcher.gate_admission(state, NOW)
            self.assertFalse(got['held'], got)
            self.assertIn('ready', got['line'])
            self.assertNotIn('no current reading', got['line'])
            r = watcher.read_app(state, NOW)
            self.assertEqual((r['state'], r['used']), ('ok', None), r)
            self.assertEqual(watcher.rule_verdict(r, 93, 300, NOW)[0], 'below')
            publish(99)
            self.assertTrue(watcher.gate_admission(state, NOW)['held'])

class TerminalFableWorker(unittest.TestCase):
    def test_a_refusal_is_read_even_if_the_worker_closed_between_polls(self):
        import pathlib, tempfile
        with tempfile.TemporaryDirectory() as folder:
            path = pathlib.Path(folder) / 'agent.jsonl'
            rows = [
                {'type': 'assistant', 'message': {'model': 'claude-fable-5-2'}},
                {'type': 'rate_limit_event', 'rate_limit_info': {'status': 'rejected',
                    'rateLimitType': 'seven_day_overage_included', 'resetsAt': NOW + 300}},
                {'type': 'result', 'is_error': True, 'api_error_status': 429},
            ]
            path.write_text(''.join(json.dumps(row) + '\n' for row in rows))
            rejected = {'key': 'worker-1', 'agent_id': 'a1', 'name': 'northwind-design',
                        'session_id': 'this-session'}
            outsider = {**rejected, 'agent_id': 'a2', 'session_id': 'other-session'}
            def read_workers(include_done=False):
                self.assertTrue(include_done)
                return [rejected, outsider]
            registry = types.SimpleNamespace(all_agents=read_workers, platform_agent_transcript=lambda rec: path)
            with patch.object(watcher, '_load_registry', return_value=(registry, '')):
                now = int(watcher.time.time())
                refused = watcher.terminal_worker_refusals('fixture', 'this-session', set(), now)
                self.assertEqual([worker['name'] for worker in refused.values()], ['northwind-design'])
                fact = next(iter(refused.values()))
                self.assertEqual(fact['frame']['rate_limit_info']['rateLimitType'], 'seven_day_overage_included')
                self.assertEqual(watcher.terminal_worker_refusals('fixture', 'this-session', set(refused), now), {})

    def test_a_continued_or_landed_job_never_causes_a_new_refusal_wake(self):
        rows = [{'agent_id': kind, 'session_id': 'fixture', 'disposition': {'kind': kind}}
                for kind in ('continued', 'landed', 'discarded')]
        paths = []
        def transcript(rec):
            paths.append(rec['agent_id'])
            return ''
        registry = types.SimpleNamespace(all_agents=lambda **_: rows, platform_agent_transcript=transcript)
        with patch.object(watcher, '_load_registry', return_value=(registry, '')):
            watcher.terminal_worker_refusals('fixture', 'fixture', set(), NOW)
        self.assertEqual(paths, [])

    def test_the_synthetic_fable_refusal_keeps_its_provider_message(self):
        import pathlib, tempfile
        with tempfile.TemporaryDirectory() as folder:
            path = pathlib.Path(folder) / 'agent.jsonl'
            statement = "You've hit your Fable limit · resets Nov 27, 10am (Europe/London)."
            limits = {'status': 'rejected', 'rateLimitType': 'seven_day_overage_included', 'resetsAt': NOW + 300}
            row = {'type': 'assistant', 'error': 'rate_limit', 'isApiErrorMessage': True,
                   'apiErrorParams': {'rate_limit_info': limits}, 'quotaLimits': limits,
                   'message': {'model': '<synthetic>', 'content': [{'type': 'text', 'text': statement}]}}
            path.write_text(json.dumps(row) + '\n')
            rec = {'agent_id': 'a1', 'name': 'design', 'session_id': 'fixture'}
            registry = types.SimpleNamespace(all_agents=lambda **_: [rec], platform_agent_transcript=lambda _: path)
            now = int(watcher.time.time())
            with patch.object(watcher, '_load_registry', return_value=(registry, '')):
                refused = watcher.terminal_worker_refusals('fixture', 'fixture', set(), now)
                self.assertTrue(refused['a1']['frame']['isApiErrorMessage'])
                self.assertEqual(refused['a1']['frame']['message']['content'][0]['text'], statement)
                self.assertEqual(refused['a1']['frame']['apiErrorParams']['rate_limit_info'], limits)
                self.assertEqual(refused['a1']['frame']['quotaLimits'], limits)
                # A later write to the file cannot make its old refusal current.
                row['timestamp'] = now - 2 * watcher.POLL_SECONDS - 1
                path.write_text(json.dumps(row) + '\n')
                self.assertEqual(watcher.terminal_worker_refusals('fixture', 'fixture', set(), now), {})

unittest.main()
PY
