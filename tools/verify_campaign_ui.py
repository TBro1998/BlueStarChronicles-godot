"""M7 normal-entry UI verification. OS input only; diagnostic SQL is read-only."""
import argparse
import json
import time
from pathlib import Path
from tools.verify_entry_polish_ui import PolishRun, latest_sample
from tools.verify_medical_ui import click, reveal
from tools.verify_m5_ui import physical_control_center, scrap_total

class CampaignRun(PolishRun):
    def setup(self):
        self.dimensions()
        for pid in self.clients:
            self.ui(f'{pid}-map-zoom','--click',31,90,'--repeat',10,pid=pid)
            self.ui(f'{pid}-map-pick','--click',321,320,pid=pid)
            self.ui(f'{pid}-colony','--click',731,547,pid=pid)
        stamp=time.time_ns()//1000000
        self.lobby_click('claim')
        self.lobby_click('register',after=stamp)
        self.lobby_click('enter',after=stamp)
        self.wait(lambda s:'field' in s)
        self.lobby_click('refresh',pid=self.observer)
        self.lobby_click('enter',pid=self.observer)
        self.wait_clients()
        state=self.state()
        self.owner_id=next(iter(state['campaign']['assets']))
        self.initial={'total':scrap_total(state)}
        self.save('initial',state)
        self.ui('management','--move',500,450,'--key',51)
        click(self,'gather','gather')
        self.wait(lambda s:next(iter(s['residents'].values()))['work']=='gather_scrap')

    def shoot_enemy(self):
        for shot in range(35):
            state=self.state()
            if state['industry']['defense']['status']!='active': return state
            sample=latest_sample(self,self.owner,time.time_ns()//1000000)
            targets=sample['entry_layout'].get('targets',[])
            enemy=next((t for t in targets if t['kind']=='enemy'),None)
            if enemy:
                dims=json.loads((self.output/f'client-{self.owner}-dimensions.json').read_text())
                x,y=physical_control_center(enemy,sample['entry_layout']['viewport'],dims)
                self.ui(f'shoot-{len(self.actions)}','--click',x,y)
            time.sleep(1.05)
        raise TimeoutError('Raid did not finish')

    def build(self,index,x,y):
        self.ui('build-mode-'+str(len(self.actions)),'--move',500,450,'--key',50)
        sample=latest_sample(self,self.owner,time.time_ns()//1000000)
        control=sample['entry_layout']['building_type']
        dims=json.loads((self.output/f'client-{self.owner}-dimensions.json').read_text())
        px,py=physical_control_center(control,sample['entry_layout']['viewport'],dims)
        self.ui('build-picker-'+str(index),'--click',px,py)
        self.ui('building-type-'+str(index),'--click',px,py+32+22*index,'--native-events')
        previous=len(self.state().get('construction',{}).get('buildings',{}))
        self.ui('plan-'+str(index),'--click',x,y)
        self.wait(lambda s:len(s.get('construction',{}).get('buildings',{}))>previous,15)
        self.wait(lambda s:all(b['status']=='completed' for b in s['construction']['buildings'].values()),30)

    def full(self):
        self.build(0,700,400)
        self.build(1,540,260)
        self.build(2,580,450)
        self.ui('manage-crops','--move',500,450,'--key',51)
        self.choose('crop_picker',1)
        click(self,'plant','plant-herbs')
        self.wait(lambda s:s['campaign']['assets'][self.owner_id]['inventory'].get('medicine',0)>=1,80)
        click(self,'take_medicine','carry-medicine')
        self.wait(lambda s:s['industry']['players'][self.owner_id].get('items',{}).get('medicine',0)==1,15)
        self.save('medicine',self.state())
        for round in (1,2):
            if round==2:
                self.ui('manage-heal','--move',500,450,'--key',51)
                while self.state()['industry']['players'][self.owner_id]['health'] < 100:
                    if self.state()['industry']['players'][self.owner_id].get('items',{}).get('medicine',0)==0:
                        self.wait(lambda s:s['campaign']['assets'][self.owner_id]['inventory'].get('medicine',0)>0,60)
                        click(self,'take_medicine','refill-medicine-'+str(len(self.actions)))
                        self.wait(lambda s:s['industry']['players'][self.owner_id]['items']['medicine']>0,15)
                    old=self.state()['industry']['players'][self.owner_id]['health']
                    click(self,'heal','heal-between-raids-'+str(len(self.actions)))
                    self.wait(lambda s:s['industry']['players'][self.owner_id]['health']>old,15)
                time.sleep(11)
            self.ui('manage-raid-'+str(round),'--move',500,450,'--key',51)
            click(self,'defense','start-raid-'+str(round))
            self.ui('action-raid-'+str(round),'--move',500,450,'--key',49)
            state=self.shoot_enemy()
            self.save('raid-'+str(round),state)
            assert state['industry']['defense']['status']=='won',state['industry']['defense']
            assert state['industry']['defense']['round']==round
        # PvP damages confirmed actors; zero is downed, not automatically dead.
        self.ui('observer-action','--move',500,450,'--key',49,pid=self.observer)
        for shot in range(4):
            sample=latest_sample(self,self.observer,time.time_ns()//1000000)
            target=next(t for t in sample['entry_layout']['targets'] if t['kind']=='player' and t['id']==self.owner_id)
            dims=json.loads((self.output/f'client-{self.observer}-dimensions.json').read_text())
            x,y=physical_control_center(target,sample['entry_layout']['viewport'],dims)
            self.ui('pvp-shot-'+str(shot),'--click',x,y,pid=self.observer)
            time.sleep(1.05)
        self.wait(lambda s:s['industry']['players'][self.owner_id]['life']=='downed',15)
        self.ui('downed-management','--move',500,450,'--key',51)
        assert reveal(self,'heal')['disabled']
        click(self,'die','choose-death')
        self.wait(lambda s:s['industry']['players'][self.owner_id]['life']=='dead',15)
        click(self,'respawn','respawn-home')
        self.wait(lambda s:s['industry']['players'][self.owner_id]['health']==100,15)
        self.wait_clients()
        self.save('respawned',self.state())
        self.ui('respawn-action','--move',500,450,'--key',49)
        self.ui('respawn-movement','--key',87,'--hold-seconds',.5)
        before=self.state()
        self.capture_server('server-before-sleep.log')
        for pid in self.clients:self.ui('leave-'+str(pid),'--click',120,164,pid=pid)
        self.wait(lambda s:'field' not in s,150)
        self.save('asleep',self.state())
        for pid in self.clients:
            stamp=time.time_ns()//1000000
            self.lobby_click('refresh',pid=pid)
            self.lobby_click('enter',pid=pid,after=stamp)
        self.wait_clients()
        state=self.state()
        assert state['industry']['defense']==before['industry']['defense']
        assert state['industry']['players'][self.owner_id]['items']==before['industry']['players'][self.owner_id]['items']
        self.save('recovered',state)
        for pid in self.clients:self.ui('recovered-'+str(pid),pid=pid)

    def choose(self,key,index,pid=None):
        pid=pid or self.owner
        # Make enough space underneath a native popup before opening it.
        self.ui('popup-space-'+key+'-'+str(len(self.actions)),'--move',750,300,'--wheel',-30,pid=pid)
        control=reveal(self,key,pid)
        layout=latest_sample(self,pid)['entry_layout']
        dims=json.loads((self.output/f'client-{pid}-dimensions.json').read_text())
        x,y=physical_control_center(control,layout['viewport'],dims)
        click(self,key,'open-'+key+'-'+str(len(self.actions)),pid)
        row_y=round(y+control['height']*dims['height']/layout['viewport'][1]/2+11+22*index)
        self.ui('select-'+key+'-'+str(len(self.actions)),'--click',x,row_y,'--native-events',pid=pid)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--setup-only',action='store_true')
    args=parser.parse_args()
    run=CampaignRun(args.runtime,args.output)
    try:
        run.setup()
        run.save('setup',run.state())
        run.ui('setup-owner')
        run.ui('setup-observer',pid=run.observer)
        if not args.setup_only: run.full()
        run.save('summary',{'passed':True,'scope':'normal entry only' if args.setup_only else 'normal entry, farm/hospital, carried medicine, two victorious raids, PvP downing/death/respawn, two-client sleep recovery'})
    except Exception as exc:
        run.save('summary',{'passed':False,'error':repr(exc)})
        try:run.capture_server('server-failure.log')
        except Exception:pass
        raise

if __name__=='__main__':main()
