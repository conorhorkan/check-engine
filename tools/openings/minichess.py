import re
F='abcdefgh'
def sq(s): return F.index(s[0]), int(s[1])-1
def nm(f,r): return F[f]+str(r+1)
START='rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1'
class Pos:
    def __init__(s,fen=START):
        p=fen.split(); s.b={}
        for ri,row in enumerate(p[0].split('/')):
            f=0
            for ch in row:
                if ch.isdigit(): f+=int(ch)
                else: s.b[(f,7-ri)]=ch; f+=1
        s.w=p[1]=='w'; s.cr=p[2] if p[2]!='-' else ''; s.ep=None if p[3]=='-' else sq(p[3])
    def copy(s):
        n=Pos.__new__(Pos); n.b=dict(s.b); n.w=s.w; n.cr=s.cr; n.ep=s.ep; return n
    def fen(s):
        rows=[]
        for r in range(7,-1,-1):
            o='';e=0
            for f in range(8):
                c=s.b.get((f,r))
                if c: o+=(str(e) if e else '')+c; e=0
                else: e+=1
            rows.append(o+(str(e) if e else ''))
        return '/'.join(rows)+(' w ' if s.w else ' b ')+(s.cr or '-')+' '+(nm(*s.ep) if s.ep else '-')
    def own(s,c): return c and (c.isupper()==s.w)
    def attacked(s,t,byw):
        for (f,r),c in s.b.items():
            if c.isupper()!=byw: continue
            if t in s.targets((f,r),c,att=True): return True
        return False
    def targets(s,fr,c,att=False):
        f,r=fr; P=c.upper(); w=c.isupper(); out=[]
        def ray(ds,slide):
            for df,dr in ds:
                x,y=f+df,r+dr
                while 0<=x<8 and 0<=y<8:
                    t=s.b.get((x,y))
                    if t is None: out.append((x,y))
                    else:
                        if t.isupper()!=w: out.append((x,y))
                        break
                    if not slide: break
                    x+=df;y+=dr
        if P=='N': ray([(1,2),(2,1),(-1,2),(-2,1),(1,-2),(2,-1),(-1,-2),(-2,-1)],False)
        elif P=='B': ray([(1,1),(1,-1),(-1,1),(-1,-1)],True)
        elif P=='R': ray([(1,0),(-1,0),(0,1),(0,-1)],True)
        elif P=='Q': ray([(1,1),(1,-1),(-1,1),(-1,-1),(1,0),(-1,0),(0,1),(0,-1)],True)
        elif P=='K': ray([(1,1),(1,-1),(-1,1),(-1,-1),(1,0),(-1,0),(0,1),(0,-1)],False)
        elif P=='P':
            d=1 if w else -1
            for df in(-1,1):
                x,y=f+df,r+d
                if 0<=x<8 and 0<=y<8:
                    t=s.b.get((x,y))
                    if att or (t and t.isupper()!=w) or s.ep==(x,y): out.append((x,y))
            if not att:
                if (f,r+d) not in s.b and 0<=r+d<8:
                    out.append((f,r+d))
                    if r==(1 if w else 6) and (f,r+2*d) not in s.b: out.append((f,r+2*d))
        return out
    def push(s,fr,to,promo=None):
        n=s.copy(); c=n.b.pop(fr); P=c.upper(); extra=None
        if P=='P' and to==s.ep and to not in s.b: n.b.pop((to[0],fr[1]),None)
        if P=='K' and abs(to[0]-fr[0])==2:
            r=fr[1]
            if to[0]==6: n.b[(5,r)]=n.b.pop((7,r)); extra=(nm(7,r),nm(5,r))
            else: n.b[(3,r)]=n.b.pop((0,r)); extra=(nm(0,r),nm(3,r))
        n.b[to]=(promo.upper() if c.isupper() else promo.lower()) if promo else c
        n.ep=(fr[0],(fr[1]+to[1])//2) if P=='P' and abs(to[1]-fr[1])==2 else None
        for sqr,flags in(((4,0),'KQ'),((4,7),'kq'),((0,0),'Q'),((7,0),'K'),((0,7),'q'),((7,7),'k')):
            if fr==sqr or to==sqr:
                for ch in flags: n.cr=n.cr.replace(ch,'')
        n.w=not s.w; n.extra=extra; return n
    def legal(s,fr,to):
        n=s.push(fr,to); k=[p for p,c in n.b.items() if c==('K' if s.w else 'k')][0]
        return not n.attacked(k,not s.w)
    def san(s,m):
        m=m.rstrip('+#!?')
        if m.startswith('O-O'):
            r=0 if s.w else 7; to=(6,r) if m=='O-O' else (2,r); fr=(4,r)
            return fr,to,None
        promo=None
        mm=re.match(r'^([NBRQK])?([a-h])?([1-8])?x?([a-h][1-8])(=?[NBRQ])?$',m)
        if not mm: raise ValueError(m)
        P,df,dr,t,pr=mm.groups(); P=P or 'P'; to=sq(t)
        if pr: promo=pr[-1]
        cands=[]
        for fr,c in s.b.items():
            if not s.own(c) or c.upper()!=P: continue
            if df and fr[0]!=F.index(df): continue
            if dr and fr[1]!=int(dr)-1: continue
            if to in s.targets(fr,c) and s.legal(fr,to): cands.append(fr)
        if len(cands)!=1: raise ValueError(f'{m} ambiguous {cands} {s.fen()}')
        return cands[0],to,promo
def movetext(pgn):
    body=pgn.split('\n\n',1)[1] if '\n\n' in pgn else pgn
    body=re.sub(r'\{[^}]*\}','',body); body=re.sub(r'\([^)]*\)','',body)
    toks=[t for t in body.split() if not re.match(r'^\d+\.+$',t) and t not in('1-0','0-1','1/2-1/2','*')]
    toks=[re.sub(r'^\d+\.+','',t) for t in toks]
    return [t for t in toks if t]
def san_of(pos,u):
    fr,to=sq(u[:2]),sq(u[2:4]); promo=u[4:5] or None
    c=pos.b[fr]; P=c.upper()
    if P=='K' and abs(to[0]-fr[0])==2: s='O-O' if to[0]==6 else 'O-O-O'
    else:
        cap=to in pos.b or (P=='P' and to==pos.ep)
        if P=='P': s=(F[fr[0]]+'x' if cap else '')+nm(*to)+('='+promo.upper() if promo else '')
        else:
            others=[f for f,cc in pos.b.items() if cc==c and f!=fr and to in pos.targets(f,cc) and pos.legal(f,to)]
            dis=''
            if others:
                if all(o[0]!=fr[0] for o in others): dis=F[fr[0]]
                elif all(o[1]!=fr[1] for o in others): dis=str(fr[1]+1)
                else: dis=nm(*fr)
            s=P+dis+('x' if cap else '')+nm(*to)
    n=pos.push(fr,to,promo)
    k=[p for p,cc in n.b.items() if cc==('K' if n.w else 'k')][0]
    if n.attacked(k,not n.w): s+='+'
    return s
def norm(pos,u):
    fr,to=sq(u[:2]),sq(u[2:4]); c=pos.b.get(fr)
    if c and c.upper()=='K' and pos.b.get(to,'').upper()=='R' and pos.b.get(to).isupper()==c.isupper():
        return u[:2]+('g' if to[0]==7 else 'c')+u[3]
    return u
