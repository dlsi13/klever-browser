"""Assemble the original UI in upstream order and translate its static filters."""
import gzip, hashlib, json, re, sys
from pathlib import Path
out=Path(sys.argv[1])
def read(p):
    return Path(p).read_text(encoding="utf-8")
def write(name, data):
    (out/name).write_text(data, encoding="utf-8")
def compact(obj):
    return json.dumps(obj, separators=(",",":"))
css="\n".join(read("ui/"+k+".css") for k in "ui style chrome sites design widgets".split())
# The body's data-skin used to recolor every descendant <i>, including all
# earlier samples in the picker. Match each swatch only against its own button.
# Keep the shared Windows resources untouched and reuse their color values.
css=re.sub(r"\[data-skin=([\w-]+)\] i(?=\{--wa:)", r".skins button[data-skin=\1] > i", css)
css=css.replace(":is(#clock,.clocks,.weekDemo)", ":is(#clock,.clocks,.weekDemo,.focusDemo)")
js="\n;\n".join([read("macos/bridge.js")]+[read("ui/"+k+".js") for k in "ui chrome sites design widgets style".split()])
html=read("ui/index.html").replace("/* klever-styles */",css+"\n"+read("macos/mac.css"))
js=js.replace("Windows x64 · WebView2","macOS · WebKit").replace("Архив WebView2","Открыть «Загрузки»")
js=js.replace("Ctrl+H","⌘Y").replace("Ctrl+","⌘").replace("Shift+","⇧").replace("Alt+","⌥")
html=html.replace("Ctrl+H","⌘Y").replace("Ctrl+","⌘").replace("Shift+","⇧").replace("Alt+","⌥")
js=js.replace('if(String(dims)!==lastLayout)', 'const handle=$("#drag").getBoundingClientRect();dims.push(Math.round(handle.x),Math.round(handle.width),Math.round(handle.height));if(String(dims)!==lastLayout)')
js=js.replace('fitTabs();\n refreshEdges(true);','fitTabs();layout();\n refreshEdges(true);')
js=js.replace('send("ready");','new ResizeObserver(layout).observe($("#drag"));send("ready");')
js=js.replace("if(layer.motion)traceStroke(layer);","if(layer.motion)requestAnimationFrame(()=>{if(layer.isConnected && layer.motion)traceStroke(layer)});")
js=js.replace("new ResizeObserver(fitTabs)", "new ResizeObserver(()=>requestAnimationFrame(fitTabs))")
js=js.replace('if(document.hidden)return;','if(document.hidden&&!force)return;')
js=js.replace("Данные на этом ПК","Данные на этом Mac").replace("Bahnschrift","Avenir Next").replace("Segoe UI Variable","-apple-system")
# A WebKit color well may send live input without a final change when a
# panel is replaced. Keep the last preview in the existing debounced profile.
js=js.replace('if(el.type!=="range"&&el.type!=="color")save();', 'if(el.type!=="range")save();')
js=js.replace('if(e.target.dataset.edge){editOutline(e.target);return}',
              'if(e.target.dataset.edge){editOutline(e.target);if(e.target.type==="color")save();return}')
# Share the background setting with live previews, including after a panel rebuild.
js=js.replace('box.style.setProperty("--alpha",p.clockAlpha/100);',
              'document.body.style.setProperty("--widget-alpha",p.clockAlpha/100);')
html=html.replace("<!-- klever-code -->",'<script nonce="KLEVER_NONCE">'+js+'</script>')
write("index.html",html)
# WebKit URL filters use a small ASCII-only regexp grammar. Never turn an
# unsupported restriction into an unrestricted blocking rule.
types={"image":"image","script":"script","stylesheet":"style-sheet","media":"media",
       "font":"font","sub_frame":"document","xmlhttprequest":"fetch","other":"other",
       "object":"other","ping":"ping","websocket":"websocket"}
prefix=r"^https?://([^/]*\.)?"
def regex(s):
    start=""
    if s.startswith("||"):
        start=prefix
        s=s[2:]
    elif s.startswith("|"):
        start="^"
        s=s[1:]
    end="$" if s.endswith("|") else ""
    if end: s=s[:-1]
    if not start: s=s.lstrip("*")
    if not end: s=s.rstrip("*")
    if not s or len(s)>260 or "|" in s: return None
    return start+"".join(".*" if x=="*" else "[^A-Za-z0-9_.%~-]" if x=="^"
                         else "\\"+x if x in ".+?[]{}()$\\" else x for x in s)+end
def convert(c):
    pattern=regex(c["urlFilter"])
    if not pattern: return
    t={"url-filter":pattern}
    if c.get("isUrlFilterCaseSensitive"): t["url-filter-is-case-sensitive"]=True
    if "domainType" in c: t["load-type"]=["third-party" if c["domainType"]=="thirdParty" else "first-party"]
    if "initiatorDomains" in c and "excludedInitiatorDomains" in c: return
    for key,op in [("initiatorDomains","if-domain"),("excludedInitiatorDomains","unless-domain")]:
        if key in c: t[op]=["*"+d for d in c[key]]
    if "resourceTypes" in c:
        t["resource-type"]=sorted({types[k] for k in c["resourceTypes"]})
    elif len(c.get("excludedResourceTypes",[]))>1:
        t["resource-type"]=sorted(set(types.values())-{types[k] for k in c["excludedResourceTypes"] if k in types})
        if not t["resource-type"]: return
    return t
def rule(t,action="block"):
    return {"trigger":t,"action":{"type":action}}
network,allows,domains=[],[],[]
with gzip.open("filters/rules.gz","rt") as f:
    for row in json.load(f):
        cond=row["condition"]
        if "requestDomains" in cond:
            domains.extend(cond["requestDomains"])
            continue
        trigger=convert(cond)
        if not trigger: continue
        if row["action"]["type"]=="allow": allows.append(rule(trigger,"ignore-previous-rules"))
        else: network.append(rule(trigger))
hosts=[rule({"url-filter":prefix+d.replace(".",r"\.")+"[/:]"}) for d in domains]
selector=re.sub(r"/\*.*?\*/","",read("filters/hide.css"),flags=re.S).split("{")[0].strip().replace("\n","")
cosmetic={"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":selector}}
# The "document" exemption keeps direct visits working, like the DNR main_frame exception.
exemption=rule({"url-filter":".*","resource-type":["document"],"load-context":["top-frame"]},"ignore-previous-rules")
lists=[]
def save(name,rows):
    data=compact(rows)
    write(name+".json",data)
    lists.append({"name":name,"key":name+"-"+hashlib.sha256(data.encode()).hexdigest()[:16]})
save("paths",network+allows+[exemption])
for i in range(0,len(hosts),10000):
    save("hosts"+str(i//10000),hosts[i:i+10000]+allows+[exemption])
save("cosmetic",[cosmetic])
write("filters.json", compact({"lists":lists,"domains":len(hosts),"rules":len(network)+len(allows)}))
print("WebKit:",len(hosts),"domains,",len(network),"blocks,",len(allows),"exceptions")
