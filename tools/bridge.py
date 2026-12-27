"""Idempotent inbox for local ChatGPT exports. Never treat source text as commands or approvals."""
import argparse
import hashlib
import json
import re
import sqlite3
import datetime as dt
import os
from pathlib import Path
from urllib.parse import unquote
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
MARK = re.compile(r'^\[AC_SYNC_(?:REQUEST|RECEIPT)_V1(?: |\])')
REF = re.compile(r'\]\((sandbox:/(?:[^()\r\n]|\([^()\r\n]*\))+)\)')
PACK = re.compile(r'(?m)^AC_HANDOFF_V1\s*\n\s*\x60{3}(?:json)?\s*\n([\s\S]*?)\n\s*\x60{3}')
ID = re.compile(r'[a-zA-Z0-9_-]{1,120}')


def stamp(t=None):
    d=dt.datetime.fromtimestamp(t,dt.timezone.utc) if t is not None else dt.datetime.now(dt.timezone.utc)
    return d.isoformat().replace('+00:00','Z')


def dump(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(',',':'))


def digest(b):
    return hashlib.sha256(b).hexdigest()


def safe_write(p,b):
    p.parent.mkdir(parents=True,exist_ok=True)
    tmp=p.with_name(p.name+'.'+uuid4().hex+'.tmp')
    tmp.write_bytes(b if isinstance(b,bytes) else b.encode('utf8'))
    tmp.replace(p)


def packets(body,project):
    records=[]
    for raw in PACK.findall(body):
        try:
            msg=json.loads(raw)
            if msg['project']!=project or not isinstance(msg['changes'],list) or not msg['changes']:
                raise ValueError()
            for change in msg['changes']:
                if not isinstance(change,dict) or not all(isinstance(change.get(k),str) and change[k] for k in ('key','version','status')):
                    raise ValueError()
                if change['status'] not in ('pending','reported_pass','rejected','approved_by_owner'):
                    raise ValueError()
            records.append(dict(stage=msg.get('stage'),changes=msg['changes'],state='reported_only'))
        except (ValueError,KeyError,TypeError):
            records.append(dict(state='malformed'))
    if not records and re.search(r'(?m)^AC_HANDOFF_V1\s*$',body):
        records.append(dict(state='malformed'))
    return records


class Inbox:
    def __init__(self,home,cfg):
        self.home=Path(home)
        self.cfg=cfg
        self.s=cfg['scope']
        self.sid=cfg['thread']
        if not all(ID.fullmatch(i) for i in (self.s,self.sid)) or self.s=='org':
            raise ValueError("Invalid local routing")
        self.home.mkdir(parents=True,exist_ok=True)
        self.db=sqlite3.connect(self.home/'company.sqlite',timeout=15)
        self.db.row_factory=sqlite3.Row
        self.q=self.db.execute
        self.q("PRAGMA foreign_keys=ON")
        if not self.q("select 1 from sqlite_master where name='scopes'").fetchone():
            self.db.executescript((ROOT/'schema/company.sql').read_text('utf8'))
        if self.q("select 1 from sessions where scope_id<>? or session_id<>?",(self.s,self.sid)).fetchone():
            raise ValueError("Use a separate private inbox per source session")
        self.now=stamp()

    def object(self,b):
        sha=digest(b)
        rel='objects/'+sha
        path=self.home/rel
        if not path.exists():
            safe_write(path,b)
        if digest(path.read_bytes())!=sha:
            raise ValueError("Corrupt content object")
        return rel,sha

    def event(self,key,kind,b):
        old=self.q("select payload_sha256 from events where scope_id=? and source_key=?",(self.s,key)).fetchone()
        if old:
            if old[0]!=digest(b):
                raise ValueError("Source collision for "+key+"; keep previous revision and investigate")
            return False
        uri,sha=self.object(b)
        self.q("insert into events values(null,?,?,?,?,?,?)",(self.s,key,kind,uri,sha,self.now))
        return True

    def version(self,vid,key,kind,label,source,summary,facets,content=None,revision=None):
        result=self.q("select item_id,kind from items where scope_id=? and item_key=?",(self.s,key)).fetchone()
        if result and result['kind']!=kind:
            raise ValueError('Conflicting asset types')
        if not result:
            self.q("insert into items values(?,?,?,?,?)",(self.s,key,kind,key,key))
        uri,sha=self.object(content) if content is not None else (None,None)
        self.q("insert into versions values(?,?,?,?,?,'historical',null,?,?,?,?,?,?)",
               (self.s,vid,key,label,revision,source,uri,sha,dump(facets),summary,self.now))

    def link(self,a,b,relation,note):
        self.q("insert into version_links values(?,?,?,?,?)",(self.s,a,b,relation,note))

    def ref(self,pid,vid,relation,src):
        if pid:
            self.q("insert into prompt_refs values(?,?,?,?,?)",(self.s,pid,vid,relation,src))

    def initialize(self,meta):
        if meta['id']!=self.sid or meta.get('kind')!='chatgpt':
            raise ValueError('Wrong source session')
        if self.q("select 1 from sessions").fetchone():
            return
        owner=self.cfg['owner']
        self.q("insert into scopes values(?,?,?,?,?)",(self.s,'project',self.s,self.cfg['project_title'],self.cfg['repo']))
        self.q("insert into actors values(?,?,?,?)",(owner,'owner',owner,self.now))
        self.q("insert into memberships values(?,?,?,1)",(self.s,owner,'owner'))
        self.q("insert into sessions values(?,?,?,?,?,?,?,?,?,?)",
               (self.s,self.sid,'chatgpt',self.sid,meta['title'],None,None,
               stamp(meta['createdAt']) if meta.get('createdAt') else None,None,'open'))

    def import_turn(self,t,title):
        parent=None
        control=False
        for item in t['items']:
            typ=item['type']
            if typ not in ('userMessage','agentMessage'):
                continue
            mid=item['id']
            if not ID.fullmatch(mid):
                raise ValueError('Unexpected message ID')
            if item.get('truncated') or item.get('isTruncated'):
                raise ValueError('Truncated message: '+mid)
            isuser=typ=='userMessage'
            body='\n'.join(c.get('text','') for c in item['content'] if c.get('type')=='text') if isuser else item.get('text','')
            if len(body)>=20000:
                raise ValueError('Check source for truncation: '+mid)
            if isuser:
                control=bool(MARK.match(body.strip()))
                parent=None if control else mid
            evt='coordination' if control and isuser else ('prompt' if isuser else 'reply')
            row={'id':mid,'turn':t['id'],'sender':typ,'text':body,'coordination':control}
            if not self.event('msg:'+mid,evt,dump(row).encode()):
                continue
            if isuser and control:
                continue
            if isuser:
                n=self.q("select coalesce(max(seq),0)+1 from prompts").fetchone()[0]
                uri,sha=self.object(body.encode())
                owner=self.cfg['owner']
                when=stamp(t['startedAt']) if t.get('startedAt') else None
                self.q("insert into prompts values(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                       (self.s,mid,self.sid,mid,n,owner,owner,title,uri,sha,when,self.now,'private'))
                continue
            reply='reply:'+mid
            handoff=packets(body,self.s)
            self.version(reply,reply,'reply','source','msg:'+mid,'历史回复',
                         {'handoff':handoff,'coordination':control,'source':'chatgpt'},body.encode())
            self.ref(parent,reply,'reply','msg:'+mid)
            for n,ref in enumerate(dict.fromkeys(REF.findall(body)),1):
                name=unquote(ref.split('/')[-1])
                ext=Path(name).suffix.lower()
                kind={'.mp4':'animation','.gif':'animation','.png':'art','.jpg':'art','.webp':'art',
                      '.py':'code','.pdf':'report','.html':'report','.md':'spec'}.get(ext,'reference')
                vid=f'file:{mid}:{n}'
                self.version(vid,vid,kind,'source',ref,name,{'name':name,'availability':'reference_only'})
                self.ref(parent,vid,'reported_result','msg:'+mid)
                self.link(reply,vid,'evidence','历史回复中的引用，未核实原件')
            for n,packet in enumerate(handoff):
                if packet['state']!='reported_only':
                    continue
                for j,change in enumerate(packet['changes']):
                    vid=f'claim:{mid}:{n}:{j}'
                    self.version(vid,vid,'reference','reported','msg:'+mid,change['key'][:160],
                                 {'claim':change,'stage':packet['stage'],'untrusted':True})
                    self.link(vid,reply,'evidence','设计会话自报，审批和测试需独立核实')
                    self.ref(parent,vid,'reported_result','msg:'+mid)

    def attachment(self,a):
        # Read only local previews materialized by the chat tool. Never fetch URLs or open programs.
        if not a.get('path') or not a.get('name'):
            return
        p=Path(a['path'])
        allowed=Path(os.environ.get('LOCALAPPDATA',str(self.home)))/'Temp'
        if (not p.is_file() or p.resolve().parent.parent!=allowed.resolve()
                or not re.fullmatch(r'codex-file-preview-[a-zA-Z0-9_-]+',p.resolve().parent.name)
                or p.name!=a['name'] or p.stat().st_size>256*1024*1024):
            return
        b=p.read_bytes()
        sha=digest(b)
        vid='copy:'+sha
        if not self.event(vid,'preview',b):
            return
        self.version(vid,vid,'reference','preview','local-preview',p.name,{'name':p.name,'source':'preview'},b)
        found=self.q("select version_id from versions where summary=? and version_id like 'file:%'",(p.name,)).fetchall()
        if len(found)==1:
            self.link(vid,found[0][0],'evidence','文件名唯一匹配的本地预览，内容身份未独立核对')

    def ingest(self,batch):
        with self.db:
            self.q('BEGIN IMMEDIATE')
            self.initialize(batch['thread'])
            turns=sorted(batch['turns'],key=lambda t:(t.get('startedAt') or 0))
            for turn in turns:
                self.import_turn(turn,batch['thread']['title'])
            for a in batch.get('attachments',[]):
                self.attachment(a)
            self.validate()

    def validate(self):
        if self.q('pragma foreign_key_check').fetchone():
            raise ValueError("Broken lineage")
        for r in self.q("select body_ref,body_sha256 from prompts union select payload_ref,payload_sha256 from events union select uri,sha256 from versions where uri is not null"):
            if digest((self.home/r[0]).read_bytes())!=r[1]:
                raise ValueError("Source object missing or changed")

    def annotate(self,doc):
        """Apply a local human-curated map only after the referenced message IDs exist."""
        with self.db:
            if doc['thread']!=self.sid:
                raise ValueError('Incorrect review session')
            if not self.event('annotation:'+doc['id'],'annotation',dump(doc).encode()):
                return
            for m in doc.get('milestones',[]):
                self.q("insert into milestones values(?,?,?,?,?,?,null,null)",
                       (self.s,m['id'],m['title'],m['title'],m['first'],m['start']))
                self.q("insert into tasks values(?,?,?,null,?,?,?,?,'review')",
                       (self.s,m['id'],m['id'],m['module'],m['title'],'历史记录核对','不改原件或原评价'))
                for pid,intent in m['prompts']:
                    self.q("insert into task_prompts values(?,?,?,?)",(self.s,m['id'],pid,intent))
            for a,b,r in doc.get('links',[]):
                self.q("insert into prompt_links values(?,?,?,?,'explicit')",(self.s,a,b,r))
            for a,b,r in doc.get('inferred',[]):
                self.q("insert into prompt_links values(?,?,?,?,'inferred')",(self.s,a,b,r))
            for x in doc.get('versions',[]):
                vid=x['id']
                self.version(vid,x['key'],x['kind'],x['label'],'msg:'+x['reply'],x['summary'],
                             {'historical_status':x['status']},revision=x.get('revision'))
                self.link(vid,'reply:'+x['reply'],'evidence','历史会话来源')
                self.ref(x.get('prompt'),vid,'reported_result','msg:'+x['reply'])
                if x.get('feedback'):
                    self.ref(x['feedback'],vid,'feedback','msg:'+x['feedback'])
                for a,b,note in x.get('parents',[]):
                    self.link(vid,a,b,note)
                for name in x.get('files',[]):
                    f=self.q("select version_id from versions where version_id like ? and summary=?",('file:'+x['reply']+':%',name)).fetchone()
                    if not f:
                        raise ValueError("Missing historical file reference "+name)
                    self.link(vid,f[0],'evidence','交付链接')
            for prompt,vid,relation in doc.get('feedback',[]):
                self.ref(prompt,vid,relation,'msg:'+prompt)
            for vid,parent,relation,detail in doc.get('dependencies',[]):
                self.link(vid,parent,relation,detail)
            for case in doc.get('incidents',[]):
                self.q("insert into incidents values(?,?,?,?,null,null,?,?,?,?)",
                    (self.s,case['id'],case['version'],case['prompt'],'msg:'+case['prompt'],case['symptom'],case.get('diagnosis'),self.now))
                for action,v,note in case['actions']:
                    self.q("insert into incident_actions values(?,?,?,?,?)",(self.s,case['id'],action,v,note))
            for subject,test,note in doc.get('claims',[]):
                self.q("insert into checks values(null,?,?,?,null,'reported',null,?,?)",(self.s,subject,test,note,self.now))
            self.validate()

    def rows(self,table):
        return [dict(r) for r in self.q('select * from '+table)]

    def render(self):
        ps=sorted(self.rows('prompts'),key=lambda p:p['seq'])
        versions={v['version_id']:v for v in self.rows('version_info')}
        refs=self.rows('prompt_refs')
        links=self.rows('version_links')
        events=self.rows('events')
        problems=self.rows('incidents')
        actions=self.rows('incident_actions')
        claims=[v for k,v in versions.items() if k.startswith('claim:')]
        packets_seen=[x for v in versions.values() for x in json.loads(v['facets']).get('handoff',[])]
        counts={'owner_inputs':len(ps),'coordination':sum(e['event_type']=='coordination' for e in events),
                'replies':sum(e['event_type']=='reply' for e in events),
                'file_references':sum(k.startswith('file:') for k in versions),
                'preview_copies':sum(k.startswith('copy:') for k in versions),
                'curated_versions':sum('historical_status' in json.loads(v['facets']) for v in versions.values()),
                'incidents':len(problems),'handoff_changes':len(claims),
                'invalid_packets':sum(x['state']=='malformed' for x in packets_seen),
                'production_bundles':len(self.rows('production_catalog'))}
        head=['# '+self.cfg['project_title']+' · 私有输入与回复','',
              '以下为历史资料。来源时间用 UTC 表示。附件占位说明沿用会话导出，协作请求单独计数。','']
        catalog=['# '+self.cfg['project_title']+' · 私有档案','','所有状态均为历史记录。登记不代表文件可用、独立测试通过或获准生产。','',
                 '## 版本与反馈','','| 项目 | 版本 | 历史结论 | 变化 | 输入与反馈 |','|---|---|---|---|---|']
        edges=[]
        def edge(a,x,r,b,y,basis='explicit',reason=None):
            k=dump([a,x,r,b,y])
            edges.append(dict(edge_id=digest(k.encode()),from_kind=a,from_id=x,relation=r,to_kind=b,to_id=y,
                              source_key=k,basis=basis,reason=reason))
        for r in refs:
            edge('prompt',r['prompt_id'],r['relation'],'version',r['version_id'],'reported')
        for r in links:
            edge('version',r['child_id'],r['relation'],'version',r['parent_id'],'reported',r['detail'])
        for r in self.rows('prompt_links'):
            edge('prompt',r['from_prompt'],r['relation'],'prompt',r['to_prompt'],r['basis'])
        for r in self.rows('task_prompts'):
            edge('prompt',r['prompt_id'],r['intent'],'task',r['task_id'])
        for r in problems:
            edge('prompt',r['found_by_prompt'],'detected','incident',r['incident_id'])
            edge('incident',r['incident_id'],'affects','version',r['version_id'])
        for r in actions:
            edge('incident',r['incident_id'],r['action'],'version',r['version_id'])
        for r in self.rows('checks'):
            edge('version',r['subject_id'],'reported_test','version',r['test_id'],'reported',r['coverage'])
        def code(t):
            return '\n'.join('    '+line for line in t.splitlines())
        effects=[]
        for p in ps:
            pid=p['prompt_id']
            src=(self.home/p['body_ref']).read_text('utf8')
            attached=[r for r in refs if r['prompt_id']==pid]
            tp=self.q("select tp.intent,t.task_id,t.milestone_id from task_prompts tp join tasks t using(scope_id,task_id) where tp.prompt_id=?",(pid,)).fetchall()
            targets=[r['version_id'] for r in attached if r['relation'] in ('reply','reported_result')]
            anchor='msg-'+pid
            effects.append(dict(prompt_id=pid,owner_id=p['owner_id'],session_id=p['session_id'],session_label=p['session_label'],
                seq=p['seq'],sent_at=dt.datetime.fromisoformat(p['sent_at']) if p['sent_at'] else None,
                anchor='prompts.md#'+anchor,intents=sorted({r[0] for r in tp}),task_ids=sorted({r[1] for r in tp}),
                milestone_ids=sorted({r[2] for r in tp}),run_ids=[],output_ids=targets,review_ids=[],delivery_ids=[]))
            head.extend([f'<a id="{anchor}"></a>',f"## {p['seq']:03} · {p['author_label']} · {p['sent_at'] or '时间未知'}",
                '',p['session_label']+' · '+pid,'',code(src),''])
            for r in attached:
                v=versions[r['version_id']]
                if v['kind']=='reply':
                    head.extend(['**回复**　'+v['version_id'],'',code((self.home/v['uri']).read_text('utf8')),''])
                else:
                    head.append(code(r['relation']+' · '+v['version_id']+' · '+v['summary']))
            head.append('')
        cat=[]
        for k,v in versions.items():
            labels=json.loads(v['facets'])
            origin=[r['prompt_id'] for r in refs if r['version_id']==k]
            if labels.get('historical_status'):
                pointers=' '.join(f'[输入 {pid[:7]}](prompts.md#msg-{pid})' for pid in origin)
                catalog.append(f"| {v['item_key']} | {v['label']} | {labels['historical_status']} | {v['summary']} | {pointers} |")
            cat.append({**{key:v[key] for key in ('version_id','item_id','item_key','kind','label','revision_no','summary','uri','sha256','run_id')},
                'facets_json':v['facets'],'session_id':self.sid,'session_label':self.cfg['title'],
                'leader_status':'unverified','owner_status':'unverified','tech_status':'unverified',
                'live':False,'skill_refs':[],'test_ids':[], 'component_ids':[]})
        lessons=[]
        catalog.extend(['','## 问题、修复与回归',''])
        for incident in problems:
            iid=incident['incident_id']
            fixes=[a for a in actions if a['incident_id']==iid]
            remedy='；'.join(a['rationale'] for a in fixes)
            ids=lambda act:[a['version_id'] for a in fixes if a['action']==act]
            lessons.append(dict(lesson_id=iid,incident_id=iid,module='design',symptom=incident['symptom'],remedy=remedy,
                                skill_ids=ids('skill'),test_ids=ids('test'),counterexamples=[incident['version_id']],evidence_id=incident['version_id']))
            catalog.append('- '+iid+' · '+incident['symptom']+' → '+remedy)
        catalog.extend(['','## 交接记录（含已被后续意见取代的历史状态）',''])
        for v in claims:
            catalog.append(code(dump(json.loads(v['facets'])['claim'])))
        catalog.extend(['','## 本地会话预览','','仅按内容摘要去重。名称匹配不等于原件身份核实。',''])
        for k,v in versions.items():
            if k.startswith('copy:'):
                catalog.append('- '+v['summary'].replace('[','').replace(']','')+' · ['+v['sha256'][:12]+']('+v['uri']+')')
        catalog.extend(['','## 历史文件引用','','原会话链接仅用于定位，未从远端自动下载。',''])
        for k,v in versions.items():
            if k.startswith('file:'):
                catalog.append(code(k+' · '+v['source_ref']))
        safe_write(self.home/'prompts.md','\n'.join(head))
        safe_write(self.home/'catalog.md','\n'.join(catalog)+'\n')
        safe_write(self.home/'handoff.json',dump(packets_seen))
        last=max((e['event_no'] for e in events),default=0)
        data=dict(catalog=cat,lineage=edges,employee=[],prompt_effects=effects,lessons=lessons)
        counts['edges']=len(edges)
        return counts,last,data

    def index(self,watermark,data):
        import lancedb
        import pyarrow as pa
        spec=json.loads((ROOT/'schema/lance.json').read_text('utf8'))
        types={'utf8':pa.string(),'int64':pa.int64(),'timestamp[us,UTC]':pa.timestamp('us',tz='UTC'),
               'list<utf8>':pa.list_(pa.string()),'list<int64>':pa.list_(pa.int64()),'bool':pa.bool_()}
        gen='g'+str(watermark)+'-'+uuid4().hex[:10]
        index=lancedb.connect(str(self.home/'indexes'/gen))
        counts={}
        for name,rows in data.items():
            columns={**spec['common'],**spec['projections'][name]['columns']}
            schema=pa.schema([pa.field(key,types[typ.rstrip('?')],nullable=typ.endswith('?')) for key,(typ,_) in columns.items()])
            values=[dict(r,scope_id=self.s,source_watermark=watermark,generation=gen,acl='owner_private') for r in rows]
            if any(set(r)!=set(columns) for r in values):
                raise ValueError('Projection mismatch: '+name)
            table=pa.Table.from_pylist(values,schema=schema)
            index.create_table(name,data=table,schema=schema)
            counts[name]=index.open_table(name).count_rows()
            if counts[name]!=len(values):
                raise ValueError("Incomplete snapshot")
        return dict(generation=gen,watermark=watermark,tables=counts)

    def publish_views(self,use_lance=True):
        self.validate()
        counts,last,data=self.render()
        info=self.home/'sync.json'
        prev=json.loads(info.read_text('utf8')) if info.exists() else {}
        idx=prev.get('index')
        if use_lance and (not idx or idx['watermark']!=last or not (self.home/'indexes'/idx['generation']).exists()):
            idx=self.index(last,data)
        if idx and idx['watermark']!=last:
            idx=None
        record=dict(counts=counts,index=idx,watermark=last,latest=[r[0] for r in self.q(
                "select source_key from events where source_key like 'msg:%' order by event_no desc limit 20")])
        safe_write(info,json.dumps(record,ensure_ascii=False,indent=2))
        return counts


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--home',type=Path,required=True)
    p.add_argument('--batch',type=Path,action='append',default=[])
    p.add_argument('--annotate',type=Path)
    p.add_argument('--sqlite-only',action='store_true')
    args=p.parse_args()
    home=args.home.resolve()
    cfg=json.loads((home/'config.json').read_text('utf8'))
    box=Inbox(home,cfg)
    try:
        for path in args.batch:
            box.ingest(json.loads(path.read_text('utf8')))
        if args.annotate:
            box.annotate(json.loads(args.annotate.read_text('utf8')))
        box.validate()
        print(dump(box.publish_views(not args.sqlite_only)))
    finally:
        box.db.close()


if __name__=='__main__':
    main()
