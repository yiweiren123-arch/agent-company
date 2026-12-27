"""Run with unittest discover. All examples use invented session and message IDs."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
from bridge import Inbox, packets

CFG=dict(scope='demo',repo='demo',project_title='Demo',owner='owner',thread='sample',title='Design')


def record(q='read me',a='result',n='1'):
    items=[dict(type='userMessage',id='u'+n,content=[dict(type='text',text=q)])]
    if a is not None:
        items.append(dict(type='agentMessage',id='a'+n,text=a))
    return dict(thread=dict(id='sample',kind='chatgpt',title='Design'),
                turns=[dict(id=n,startedAt=int(n),items=items)])


class ImportTests(unittest.TestCase):
    def setUp(self):
        d=tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.box=Inbox(d.name,CFG)
        self.addCleanup(self.box.db.close)

    def test_overlap_delayed_answer(self):
        b=self.box
        b.ingest(record(a=None))
        b.ingest(record())
        prev=b.publish_views(False)
        b.ingest(record())
        self.assertEqual(prev,b.publish_views(False))
        self.assertEqual((prev['owner_inputs'],prev['replies'],prev['edges']),(1,1,1))

    def test_request_excluded_and_claim_not_approved(self):
        body='AC_HANDOFF_V1\n'+'\x60'*3+'json\n'+json.dumps(dict(project='demo',
            changes=[dict(key='cat',version='v2',status='approved_by_owner')]))+'\n'+'\x60'*3
        self.box.ingest(record('[AC_SYNC_REQUEST_V1 | demo | ping]',body))
        c=self.box.publish_views(False)
        self.assertEqual((c['owner_inputs'],c['handoff_changes'],c['production_bundles']),(0,1,0))
        self.assertFalse(self.box.rows('reviews'))
        self.assertFalse(self.box.rows('checks'))

    def test_malformed(self):
        self.assertEqual(packets('AC_HANDOFF_V1\ninvalid','demo'),[dict(state='malformed')])

    def test_wrong_source(self):
        r=record()
        r['thread']['id']='somewhere'
        with self.assertRaises(ValueError):
            self.box.ingest(r)
        self.assertEqual(self.box.rows('events'),[])

    def test_change_detected(self):
        self.box.ingest(record())
        with self.assertRaises(ValueError):
            self.box.ingest(record('changed'))
        self.assertEqual(len(self.box.rows('prompts')),1)

    def test_file_reference_is_not_a_copy(self):
        r=record(a='[one](sandbox:/tmp/demo(1).pdf)')
        r['attachments']=[{'name':'bridge.py','path':str(Path(__file__))},{}]
        self.box.ingest(r)
        self.assertEqual(self.box.publish_views(False)['preview_copies'],0)
        self.assertEqual(self.box.rows('versions')[-1]['summary'],'demo(1).pdf')

    def test_broken_object(self):
        self.box.ingest(record())
        ref=self.box.rows('prompts')[0]['body_ref']
        (self.box.home/ref).write_bytes(b'edited')
        with self.assertRaises(ValueError):
            self.box.publish_views(False)

    def test_inferred_links(self):
        self.box.ingest(record())
        self.box.ingest(record(n='2'))
        d=dict(thread='sample',id='rev',inferred=[['u2','u1','continues']])
        self.box.annotate(d)
        self.box.annotate(d)
        self.assertEqual([r['basis'] for r in self.box.rows('prompt_links')],['inferred'])
        self.assertEqual(self.box.publish_views(False)['edges'],3)
