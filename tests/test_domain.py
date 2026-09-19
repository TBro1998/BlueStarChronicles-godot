import tempfile
import unittest
from pathlib import Path
from server.domain.journal import Journal
from server.domain.rules import DomainError, apply, initial


class DomainTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.now=1000
        self.path=Path(self.tmp.name)/'domain.sqlite'
        self.j=Journal(self.path,lambda:self.now);self.j.create('a',{'scrap':100,'grain':100})
        self.j.command('a','claim',{'type':'claim','owner':'alice'},actor='alice')
    def tearDown(self):self.j.close();self.tmp.cleanup()
    def command(self,id,**body):return self.j.command('a',id,body,actor='alice')
    def test_replay_restart_and_duplicate_command(self):
        cmd={'type':'register','resident':'r1'}
        first=self.j.command('a','register',cmd,actor='alice')
        self.j.close();self.j=Journal(self.path,lambda:self.now)
        self.assertTrue(self.j.command('a','register',cmd,actor='alice')['replayed'])
        self.assertEqual(self.j.replay('a')['sequence'],first['sequence'])
        with self.assertRaises(DomainError):self.j.command('a','register',{'type':'register','resident':'r2'},actor='alice')
    def test_online_and_offline_batches_produce_identical_state(self):
        state=initial(1000,{'grain':100,'scrap':100})
        for rid,work in [('a','gather_grain'),('b','meal'),('c','gather_scrap'),('d','metal_parts')]:
            state=apply(state,{'type':'register','resident':rid})
            state=apply(state,{'type':'assign','resident':rid,'work':work})
        online=state
        for second in range(1060,8201,60):online=apply(online,{'type':'advance','through':second})
        offline=apply(state,{'type':'advance','through':8200})
        self.assertEqual(online,offline)
        self.assertGreater(offline['inventory']['parts'],0)
        self.assertTrue(all(x>=0 for x in offline['inventory'].values()))
    def test_reservation_cancel_refunds_once(self):
        state=initial(0,{'scrap':3})
        state=apply(state,{'type':'register','resident':'a'})
        state=apply(state,{'type':'assign','resident':'a','work':'gather_scrap'})
        state=apply(state,{'type':'advance','through':120})
        state=apply(state,{'type':'assign','resident':'a','work':'metal_parts'})
        state=apply(state,{'type':'advance','through':180})
        self.assertEqual(state['inventory']['scrap'],0)
        self.assertEqual(state['reservations']['a'],{'scrap':2})
        state=apply(state,{'type':'assign','resident':'a','work':None})
        state=apply(state,{'type':'assign','resident':'a','work':None})
        self.assertEqual(state['inventory']['scrap'],2)
    def test_fencing_authorization_and_resource_conservation(self):
        with self.assertRaises(DomainError):self.j.command('a','bad',{'type':'register','resident':'r'},actor='bob')
        self.j.authority('a','one',1020)
        with self.assertRaises(DomainError):self.j.command('a','bad',{'type':'register','resident':'r'},actor='alice',generation='two')
        self.now=1021
        with self.assertRaises(DomainError):self.j.command('a','bad',{'type':'register','resident':'r'},actor='alice',generation='one')
        self.j.authority('a','two',1040)
        self.command('r',type='register',resident='r')
        self.command('w',type='assign',resident='r',work='gather_scrap')
        self.now=20000;self.j.catch_up('a')
        state=self.j.read('a')['state']
        self.assertEqual(state['resources']['scrap']+state['inventory']['scrap'],100)
    def test_projection_rebuild_requires_valid_complete_event_chain(self):
        self.command('resident',type='register',resident='r')
        before=self.j.read('a')
        self.j.db.execute("UPDATE colonies SET state='{}' WHERE block='a'")
        restored=self.j.rebuild('a')
        self.assertEqual(restored,before)
        self.j.db.execute("DELETE FROM colonies WHERE block='a'")
        self.assertEqual(self.j.rebuild('a'),before)
        self.j.db.execute("UPDATE events SET chain='corrupt' WHERE seq=1")
        with self.assertRaises(DomainError):self.j.rebuild('a')

    def test_corruption_is_detected(self):
        self.j.db.execute("UPDATE events SET result='bad' WHERE seq=0")
        with self.assertRaises(DomainError):self.j.replay('a')
    def test_failed_commit_rolls_back_event_and_projection(self):
        before=self.j.read('a')
        self.j.db.execute("CREATE TRIGGER reject_update BEFORE UPDATE ON colonies BEGIN SELECT RAISE(ABORT,'disk'); END")
        with self.assertRaises(Exception):self.command('r',type='register',resident='r')
        self.assertEqual(self.j.read('a'),before)
        self.assertEqual(self.j.db.execute('SELECT COUNT(*) FROM events').fetchone()[0],2)
    def test_catchup_is_bounded_without_losing_remaining_time(self):
        self.now=1000+600*60
        self.j.catch_up('a');self.assertEqual(self.j.read('a')['state']['cursor'],1000+240*60)
        self.j.catch_up('a');self.j.catch_up('a')
        self.assertEqual(self.j.read('a')['state']['cursor'],self.now)
        before=self.j.read('a');self.j.catch_up('a');self.assertEqual(self.j.read('a'),before)

if __name__=='__main__':unittest.main()
