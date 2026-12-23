import sys,re,subprocess,functools,os,shutil
R=sys.argv[1]; OUT=sys.argv[2]
def cmp(a,b):
    if a==b: return 0
    return -1 if subprocess.run(["dpkg","--compare-versions",a,"lt",b]).returncode==0 else 1
st=[s for s in open(R+"/Packages").read().split("\n\n") if s.strip()]
pk={}
for s in st:
    d=dict(re.findall(r"^([A-Za-z0-9-]+): (.*)$",s,re.M))
    pk.setdefault(d["Package"],[]).append((d["Version"],s,d["Filename"]))
skip=re.compile(r"(^moto-|-dbgsym$|-dev$|-doc$|-examples$|-tests$|^rungic-(docker|codex|cua|voice-agent|firefox|design|flatpak-codec|flatpak-gl|cast|agent-screen|suggestions|snapshot|codec)$|^flatpak|^gir1.2-flatpak|^libflatpak)")
keep=[]; tot=0
for n,vs in sorted(pk.items()):
    if skip.search(n): continue
    v,s,f=max(vs,key=functools.cmp_to_key(lambda x,y:cmp(x[0],y[0])))
    keep.append(s); fn=os.path.basename(f)
    shutil.copy2(R+"/"+fn, OUT+"/"+fn); tot+=os.path.getsize(OUT+"/"+fn)
    print(n,v)
open(OUT+"/Packages","w").write("\n\n".join(keep)+"\n")
print("kept",len(keep),"bytes",tot,file=sys.stderr)
