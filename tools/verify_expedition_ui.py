"""M8 two-real-block normal UI runner. OS input only; SQL is read-only."""
import argparse
import json
import time
from pathlib import Path
from tools.verify_campaign_ui import CampaignRun
from tools.verify_m5_ui import physical_control_center, scrap_total
from tools.verify_entry_polish_ui import latest_sample

class ExpeditionRun(CampaignRun):
    block = 'grid-v1/6029/2424'

    def state(self):
        return json.loads(self.query("SELECT state FROM colonies WHERE block='" + self.block + "'")[0][0])

    def profile(self, actor):
        return json.loads(self.query("SELECT payload FROM campaign_players WHERE player='" + actor + "'")[0][0])

    def lobby_click(self, button, pid=None, after=0):
        pid = pid or self.owner
        log = self.runtime_path.parent / f'client-{self.clients.index(pid)}.log'
        after=max(after,getattr(self,'lobby_after',{}).get(pid,0))
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline:
            rows = [json.loads(line.split(' ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines() if line.startswith('COLONY_UI_READY ')]
            if rows and rows[-1]['unix_ms'] > after:
                row = rows[-1]
                control = row['buttons'][button]
                if not control['disabled']:
                    if control['y'] < 35 or control['y'] > row['viewport'][1]-35:
                        self.ui('scroll-lobby-'+str(len(self.actions)), '--move', 700, 320, '--wheel', -5 if control['y'] > 35 else 5, pid=pid)
                        time.sleep(.3)
                        continue
                    dims = json.loads((self.output/f'client-{pid}-dimensions.json').read_text())
                    x,y = physical_control_center(control, row['viewport'], dims)
                    stamp=time.time_ns()//1000000
                    self.ui('lobby-'+button+'-'+str(len(self.actions)), '--click', x, y, pid=pid)
                    if not hasattr(self,'lobby_after'): self.lobby_after={}
                    self.lobby_after[pid]=stamp
                    time.sleep(.5)
                    return row
            time.sleep(.25)
        raise TimeoutError('Lobby control unavailable: '+button)

    def setup_two(self):
        self.dimensions()
        for pid,x,y in [(self.owner,321,320),(self.observer,175,237)]:
            self.ui('map-zoom-'+str(pid),'--click',31,90,'--repeat',10,pid=pid)
            self.ui('map-select-'+str(pid),'--click',x,y,pid=pid)
            self.ui('map-enter-'+str(pid),'--click',731,547,pid=pid)
            self.lobby_click('claim',pid=pid)
            self.lobby_click('register',pid=pid)
            self.lobby_click('enter',pid=pid)
        end=time.monotonic()+100
        while time.monotonic()<end:
            rows=self.query('SELECT block,state FROM colonies')
            states={b:json.loads(s) for b,s in rows}
            if len(states)==2 and all('field' in s for s in states.values()): break
            time.sleep(.5)
        else: raise TimeoutError('Two real blocks did not start')
        self.save('two-blocks',states)
        assert set(states)==set(self.runtime['blocks']), list(states)
        self.owner_id=next(iter(states[self.block]['campaign']['assets']))
        self.ui('owner-management','--move',500,450,'--key',51)
        from tools.verify_medical_ui import click
        click(self,'gather','owner-gather')
        self.save('setup',{'passed':True,'blocks':list(states),'owner':self.owner_id})

    def await_running(self,pid):
        deadline=time.monotonic()+120
        while time.monotonic()<deadline:
            sample=latest_sample(self,pid,time.time_ns()//1000000)
            if sample.get('running'): return sample
        raise TimeoutError('Client did not enter running state')

    def depart(self, pid):
        if not hasattr(self,'lobby_after'): self.lobby_after={}
        self.lobby_after[pid]=time.time_ns()//1000000
        self.ui('leave-'+str(len(self.actions)), '--click',120,164,pid=pid)
        time.sleep(2)

    def map_travel(self, x, y, pid=None):
        pid=pid or self.owner
        self.lobby_click('map',pid=pid)
        self.ui('destination-'+str(len(self.actions)),'--click',x,y,pid=pid)
        self.lobby_after[pid]=time.time_ns()//1000000
        self.ui('destination-enter-'+str(len(self.actions)),'--click',731,547,pid=pid)
        time.sleep(2)

    def expedition(self):
        from tools.verify_medical_ui import click
        self.dimensions()
        self.block=self.runtime['blocks'][0]
        self.owner_id=next(iter(self.state()['campaign']['assets']))
        self.depart(self.owner)
        for _ in range(3): self.lobby_click('load_scrap')
        self.save('loaded-profile',self.profile(self.owner_id))
        assert self.profile(self.owner_id)['items']['scrap']==12
        self.depart(self.observer)
        self.map_travel(175,237)
        self.block=self.runtime['blocks'][1]
        self.lobby_click('outpost')
        self.wait(lambda s:'field' not in s,150)
        self.lobby_click('refresh')
        self.lobby_click('register')
        self.lobby_click('enter')
        self.wait(lambda s:'field' in s)
        self.await_running(self.owner)
        self.depart(self.owner)
        self.lobby_click('unload_scrap')
        self.lobby_click('unload_scrap')
        self.lobby_click('enter')
        self.lobby_click('refresh',pid=self.observer)
        self.lobby_click('enter',pid=self.observer)
        self.wait_clients()
        state=self.state()
        assert state['campaign']['issued_scrap']==12
        assert state['campaign']['outpost_scrap_spent']==4
        assert state['campaign']['assets'][self.owner_id]['inventory']['food']==0
        self.save('enemy-outpost',state)
        self.ui('outpost-management','--move',500,450,'--key',51)
        click(self,'gather','outpost-gather')
        self.build(0,700,400)
        self.save('outpost-warehouse',self.state())

    def resume_outpost(self):
        from tools.verify_medical_ui import click
        self.dimensions()
        self.block=self.runtime['blocks'][0]
        self.owner_id=next(iter(self.state()['campaign']['assets']))
        self.block=self.runtime['blocks'][1]
        self.lobby_click('enter')
        self.await_running(self.owner)
        self.depart(self.owner)
        self.lobby_click('unload_scrap')
        self.lobby_click('unload_scrap')
        self.lobby_click('enter')
        self.lobby_click('refresh',pid=self.observer)
        self.lobby_click('enter',pid=self.observer)
        self.wait_clients()
        self.save('enemy-outpost',self.state())
        self.ui('outpost-management','--move',500,450,'--key',51)
        click(self,'gather','outpost-gather')
        self.build(0,700,400)
        self.save('outpost-warehouse',self.state())

    def production_and_assault(self):
        from tools.verify_medical_ui import click
        self.dimensions()
        self.block=self.runtime['blocks'][0]
        self.owner_id=next(iter(self.state()['campaign']['assets']))
        self.block=self.runtime['blocks'][1]
        self.ui('manage-production','--move',500,450,'--key',51)
        click(self,'configure','process-outpost')
        self.wait(lambda s:s['campaign']['assets'][self.owner_id]['inventory'].get('alloy',0)>0,120)
        self.save('outpost-production',self.state())
        click(self,'pause','pause-outpost')
        self.ui('assault-action','--move',500,450,'--key',49)
        victim=next(k for k,v in self.state()['campaign']['assets'].items() if v['kind']=='ship')
        self.shoot_target('base',victim,lambda: self.state()['campaign']['assets'][victim]['status']=='destroyed')
        self.save('ship-destroyed',self.state())
        self.save('victim-profile',self.profile(victim))

    def shoot_target(self, kind, target_id, finished, pid=None):
        pid=pid or self.owner
        for shot in range(40):
            if finished(): return
            sample=latest_sample(self,pid,time.time_ns()//1000000)
            target=next(t for t in sample['entry_layout']['targets'] if t['kind']==kind and t['id']==target_id)
            if kind=='player' and any(other['kind']=='player' and other['id']!=target_id and abs(other['x']-target['x'])<4 and abs(other['y']-target['y'])<4 for other in sample['entry_layout']['targets']):
                self.ui('separate-actors-'+str(len(self.actions)),'--move',500,450,'--key',68,'--hold-seconds',.7,pid=pid)
                continue
            dims=json.loads((self.output/f'client-{pid}-dimensions.json').read_text())
            x,y=physical_control_center(target,sample['entry_layout']['viewport'],dims)
            self.ui('shoot-'+str(len(self.actions)),'--click',x,y,pid=pid)
            time.sleep(1.2)
        if not finished(): raise TimeoutError('Target did not reach required state')

    def rebuild(self):
        from tools.verify_medical_ui import click
        self.dimensions()
        self.block=self.runtime['blocks'][1]
        victim=next(k for k,v in self.state()['campaign']['assets'].items() if v['kind']=='ship')
        assert self.profile(victim)['ship_status']=='escaping'
        self.save('before-rebuild',self.state())
        self.depart(self.observer)
        self.map_travel(321,320,pid=self.observer)
        self.block=self.runtime['blocks'][0]
        self.lobby_click('claim',pid=self.observer)
        self.lobby_click('enter',pid=self.observer)
        self.await_running(self.observer)
        self.owner,self.observer=self.observer,self.owner
        self.owner_id=victim
        self.save('new-ship-profile',self.profile(victim))
        self.ui('rebuild-management','--move',500,450,'--key',51)
        if self.profile(victim)['life']=='dead':
            click(self,'respawn','rebuild-respawn')
            self.wait(lambda s:s['industry']['players'][victim]['life']=='alive',30)
        self.depart(self.owner)
        self.wait(lambda s:'field' not in s,150)
        self.lobby_click('refresh')
        self.lobby_click('register')
        self.lobby_click('enter')
        self.await_running(self.owner)
        self.ui('rebuild-gather-mode','--move',500,450,'--key',51)
        click(self,'gather','rebuild-gather')
        self.build(0,700,400)
        self.ui('rebuild-process-mode','--move',500,450,'--key',51)
        click(self,'configure','rebuild-process')
        self.wait(lambda s:s['campaign']['assets'][victim]['inventory'].get('alloy',0)>0,120)
        self.save('rebuilt-production',self.state())

    def medicine_travel(self):
        from tools.verify_medical_ui import click
        self.dimensions()
        self.block=self.runtime['blocks'][1]
        self.await_running(self.owner)
        self.owner_id=next(k for k,a in self.state()['campaign']['assets'].items() if a['kind']=='outpost')
        types={b['type'] for b in self.state().get('construction',{}).get('buildings',{}).values() if b.get('owner')==self.owner_id and b['status']=='completed'}
        if 'farm' not in types: self.build(1,540,260)
        if 'hospital' not in types: self.build(2,580,450)
        self.ui('manage-medicine','--move',500,450,'--key',51)
        self.choose('crop_picker',1)
        click(self,'plant','plant-herbs')
        self.wait(lambda s:s['campaign']['assets'][self.owner_id]['inventory'].get('medicine',0)>0,100)
        click(self,'take_medicine','carry-expedition-medicine')
        self.wait(lambda s:s['industry']['players'][self.owner_id].get('items',{}).get('medicine',0)>0,20)
        self.save('medicine-profile',self.profile(self.owner_id))
        self.depart(self.owner)
        self.lobby_click('return_ship')
        self.block=self.runtime['blocks'][0]
        self.lobby_click('enter')
        self.wait_clients()
        assert self.profile(self.owner_id)['items']['medicine']==1
        self.save('crossed-medicine-profile',self.profile(self.owner_id))

    def finish_setup(self):
        self.dimensions()
        self.lobby_click('claim',pid=self.observer)
        self.lobby_click('register',pid=self.observer)
        self.lobby_click('enter',pid=self.observer)
        self.block = self.runtime['blocks'][1]
        self.wait(lambda s:'field' in s)
        self.block = self.runtime['blocks'][0]
        self.owner_id=next(iter(self.state()['campaign']['assets']))
        self.ui('owner-management','--move',500,450,'--key',51)
        from tools.verify_medical_ui import click
        click(self,'gather','owner-gather')
        self.save('two-blocks',{b:json.loads(s) for b,s in self.query('SELECT block,state FROM colonies')})


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    modes=parser.add_mutually_exclusive_group()
    modes.add_argument('--assault',action='store_true')
    modes.add_argument('--rebuild',action='store_true')
    modes.add_argument('--medicine-travel',action='store_true')
    modes.add_argument('--resume-outpost',action='store_true')
    modes.add_argument('--expedition',action='store_true')
    modes.add_argument('--resume-second',action='store_true')
    args=parser.parse_args()
    run=ExpeditionRun(args.runtime,args.output)
    try:
        if args.assault: run.production_and_assault()
        elif args.rebuild: run.rebuild()
        elif args.medicine_travel: run.medicine_travel()
        elif args.resume_outpost: run.resume_outpost()
        elif args.expedition: run.expedition()
        elif args.resume_second: run.finish_setup()
        else: run.setup_two()
        stage=next((key for key in ('assault','rebuild','medicine_travel','resume_outpost','expedition','resume_second') if getattr(args,key)), 'setup_two')
        run.save('summary',{'passed':True,'stage':stage,'scope':'Only this named stage; not the complete M8 recovery matrix'})
    except Exception as exc:
        run.save('summary',{'passed':False,'error':repr(exc)})
        raise
if __name__=='__main__':main()
