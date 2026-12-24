"""hot.py <file from sample> [lines]: where the busy time went, per thread and per function, callers included."""
import re,sys,collections
# leaf frames that are waiting
idle=re.compile(r'mach_msg2_trap|__workq_kernreturn|kevent|__psynch_cvwait|__psynch_mutexwait|semaphore_(timed)?wait|__ulock_wait|__select|start_wqthread|read\b|__semwait|poll\b|nanosleep|sigsuspend')
t=open(sys.argv[1],errors='ignore').read()
g=t.split('Call graph:')[1].split('Total number in stack')[0]
thr=None;rows=[]
for l in g.splitlines():
    m=re.match(r'^([ +!:|]*)(\d+) (.*)$',l)
    if not m: continue
    d=len(m[1]); rows.append((d,int(m[2]),m[3]))
stack=[];busy=collections.Counter();tot=collections.Counter();incl=collections.Counter();cur=''
for i,(d,c,n) in enumerate(rows):
    while stack and stack[-1][0]>=d: stack.pop()
    stack.append((d,n))
    if re.match('Thread_',n): cur=re.sub(r'Thread_\d+:? *','',n)[:60] or 'unnamed'
    kids=0;j=i+1
    while j<len(rows) and rows[j][0]>d:
        if rows[j][0]==d+2: kids+=rows[j][1]
        j+=1
    self=c-kids
    if self>0 and not idle.search(n):
        busy[cur]+=self
        for f in {re.sub(r' *\+ \d+.*| *\[0x.*','',x[1]) for x in stack}: incl[f]+=self
for k,v in busy.most_common(8): print('  T',v,k)
for k,v in incl.most_common(int(sys.argv[2]) if len(sys.argv)>2 else 25):
    print('   ',v,k[:140])
