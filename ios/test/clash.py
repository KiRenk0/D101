# 查子类无意中覆盖父类方法：列出自己写的类之间同名的选择器，人工核对是否有意
import re,glob,os
src={p:open(p,encoding='utf8').read() for p in glob.glob(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','src','**','*.[mh]'),recursive=True)}
sup={};own={};ty={}
for t in src.values():
    for m in re.finditer(r'@interface\s+(\w+)\s*:\s*(\w+)',t): sup[m[1]]=m[2]
def sel(d):
    d=re.sub(r'\([^()]*(\([^()]*\)[^()]*)*\)','',d)
    k=re.findall(r'(\w+)\s*:',d)
    return ''.join(x+':' for x in k) if k else d.strip()
for t in src.values():
    for m in re.finditer(r'@(interface|implementation)\s+(\w+)(.*?)\n@end',t,re.S):
        s=own.setdefault(m[2],{})
        for d in re.finditer(r'^[-+]\s*(\(.*?)\s*[{;]',m[3],re.M): s.setdefault(sel(d[1]),d[1][:90])
        if m[1]=='interface':
            for d in re.finditer(r'@property[^;]*?(\w+)\)?(?:\([^;]*\))?;',m[3]): s.setdefault(d[1],'property'); s.setdefault('set'+d[1][0].upper()+d[1][1:]+':','property')
for c in sorted(own):
    p=sup.get(c)
    while p:
        for s in sorted(set(own[c])&set(own.get(p,{}))): print(f'{c} < {p}  {s}   | {own[c][s]} | {own[p][s]}')
        p=sup.get(p)
