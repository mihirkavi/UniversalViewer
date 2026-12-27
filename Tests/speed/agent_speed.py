# Times real agent requests on this Mac: python3 Tests/speed/agent_speed.py /tmp/uv-big.bin (a sparse test file, removed afterwards)
import json,subprocess,time,statistics as st,os,sys
b=subprocess.check_output(['swift','build','-c','release','--show-bin-path'],text=True).strip()+'/uview'
p=subprocess.Popen([b,'mcp'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,bufsize=1); n=0
def rpc(m,**k):
    global n; n+=1; t=time.perf_counter(); p.stdin.write(json.dumps(dict(jsonrpc='2.0',id=n,method=m,params=k))+'\n'); r=json.loads(p.stdout.readline()); assert r['id']==n; return r,(time.perf_counter()-t)*1000
def call(t,**a): r,ms=rpc('tools/call',name=t,arguments=a); return r['result'],ms
r,ms=rpc('initialize',protocolVersion='2025-06-18'); print('start %.0f ms'%ms, r['result']['protocolVersion'], [t['name'] for t in rpc('tools/list')[0]['result']['tools']])
r,ms=call('find_files',query='package.json'); print('first search incl. reading home %.0f ms'%ms)
for q in ['package.json','resume','lease 2025 pdf','e','zzqqxx']:
    x=[call('find_files',query=q) for _ in range(30)]; t=sorted(m for _,m in x); print('find %-16s hits %3d median %.1f ms p95 %.1f ms'%(q,x[0][0]['content'][0]['text'].count('\t')//2,st.median(t),t[28]))
F=os.path.expanduser('~/Projects/vscode-file-viewers/test/fixtures/')
for f in ['sample.docx','sample.xlsx','sample.pptx','sample.rtf','sample.csv','sample.zip','pic.png','sample.sqlite','sample.html']:
    r,a=call('read_file',path=F+f); r,m=call('read_file',path=F+f); print('read %-14s first %.0f ms then %.1f ms err=%s %s'%(f,a,m,r['isError'],[c['type'] for c in r['content']]),repr(r['content'][0]['text'][-60:]) if f[7:] in('docx','xlsx','pptx') else '')
big=sys.argv[1]; f=open(big,'wb'); f.truncate(10*2**30); f.close()
r,m=call('read_file',path=big,offset=9*2**30); print('read at 9 GB into a 10 GB file %.1f ms'%m); os.remove(big)
print('bad input:',call('read_file',path='x')[0]['isError'],call('read_file',path='/no/such')[0]['isError'],call('read_file',path='/dev/zero')[0]['isError'])
print('memory MB',int(subprocess.check_output(['ps','-o','rss=','-p',str(p.pid)]))//1024); p.stdin.close(); p.wait(5)
t=time.perf_counter(); subprocess.run([b,'find','package.json'],stdout=subprocess.DEVNULL); print('one-off command %.0f ms'%((time.perf_counter()-t)*1000))
