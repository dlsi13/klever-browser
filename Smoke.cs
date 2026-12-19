using System.Diagnostics;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;

namespace Klever;
sealed partial class Browser
{
    int testSyncCount;
    TaskCompletionSource<int>? tabRendered;
    void RegisterTestPage(CoreWebView2 page)
    {
        page.AddWebResourceRequestedFilter("https://perf.test/*", CoreWebView2WebResourceContext.All);
        page.AddWebResourceRequestedFilter("https://ads.doubleclick.net/klever-check*",CoreWebView2WebResourceContext.All);
        page.WebResourceRequested += (_, e) => {
            var uri = new Uri(e.Request.Uri);
            if(uri.Host is not ("perf.test" or "ads.doubleclick.net"))return;
            string path = uri.AbsolutePath;
            if(path is "/klever-check" or "/ads/ads.js" or "/article.txt"){
                e.Response=engine.CreateWebResourceResponse(new MemoryStream("ok"u8.ToArray()),200,"OK",
                   "Content-Type: text/plain\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store");
                return;
            }
            string html = "<!doctype html><meta charset=utf-8><title>Test " + path +
                "</title><link rel=icon href=data:,><style>article{background:linear-gradient(90deg,#eef,#fff);padding:10px}</style>" +
                string.Concat(Enumerable.Repeat("<article><h2>Клевер</h2><p>Тестовая страница</p></article>", 250));
            e.Response = engine.CreateWebResourceResponse(new MemoryStream(System.Text.Encoding.UTF8.GetBytes(html)),
                200, "OK", "Content-Type: text/html; charset=utf-8");
        };
    }

    async Task VerifyShield(List<string> log)
    {
        if(shieldError.Length>0)throw new Exception(shieldError);
        NewTab("https://perf.test/shield");
        var target=selected;
        async Task Probe(string expected)
        {
            for(int i=0;i<150 && (target.Busy || target.View?.CoreWebView2==null);i++)await Task.Delay(50);
            var page=target.View!.CoreWebView2;
            await page.ExecuteScriptAsync("""
                (async()=>{
                  window.probe=null;
                  const node=document.createElement("aside");node.className="ad-slot";document.body.append(node);
                  const fetchOK=async url=>{try{return await (await fetch(url)).text()==='ok'}catch{return false}};
                  window.probe=[getComputedStyle(node).display==='none',await fetchOK('/ads/ads.js'),await fetchOK('https://ads.doubleclick.net/klever-check'),await fetchOK('/article.txt')];
                })()
                """);
            string result="null";
            for(int i=0;i<100 && result=="null";i++){await Task.Delay(30); result=await page.ExecuteScriptAsync("window.probe");}
            log.Add("CSS hidden, ad path loaded, ad host loaded, content loaded: "+result);
            if(result!=expected)throw new Exception("Unexpected shield state: "+result);
        }
        await Probe("[true,false,false,true]");
        await ConfigureShield(System.Text.Json.JsonSerializer.SerializeToElement("site"));
        target.Busy=true;target.View!.Reload();
        await Probe("[false,true,true,true]");
        await ConfigureShield(System.Text.Json.JsonSerializer.SerializeToElement("reset"));
        target.Busy=true;target.View.Reload();
        await Probe("[true,false,false,true]");
        CloseTab(target);
    }

    async Task MeasurePages(List<string> log)
    {
        var pages = new List<Tab>();
        for (int i = 0; i < 5; i++)
        {
            NewTab("https://perf.test/" + i);
            pages.Add(selected);
            for (int j = 0; j < 100 && (selected.Busy||!selected.Title.Contains("Test")); j++) await Task.Delay(60);
            if (selected.Busy || selected.View == null || !selected.Title.Contains("Test"))
                throw new Exception("Test page not loaded: " + selected.Title);
        }
        var times = new List<double>();
        for (int i = 0; i < 20; i++)
        {
            tabRendered = new(TaskCreationOptions.RunContinuationsAsynchronously);
            var watch = Stopwatch.StartNew();
            SelectTab(pages[i % pages.Count]);
            int marked = await tabRendered.Task.WaitAsync(TimeSpan.FromSeconds(3));
            if (marked != selected.Id || !selected.View!.Visible)
                throw new Exception($"Active tab mismatch {marked} vs {selected.Id}, visible {selected.View!.Visible}");
            tabRendered = null;
            times.Add(watch.Elapsed.TotalMilliseconds);
            await Task.Delay(40);
        }
        times.Sort();
        log.Add($"5 loaded local pages, 20 switches to active tab marker: median {times[10]:F1} ms, max {times[^1]:F1} ms");
    }
    async Task MeasureTabs(List<string> log)
    {
        var first = tabs[0];
        var watch = Stopwatch.StartNew();
        int initial = testSyncCount;
        for (int i = 0; i < 36; i++) NewTab();
        for (int i = 0; i < 80; i++) SelectTab(tabs[i % tabs.Count]);
        SelectTab(first);
        foreach (var t in tabs.Skip(1).Reverse().ToArray()) CloseTab(t);
        await Task.Delay(1);
        await shell.CoreWebView2.ExecuteScriptAsync("document.querySelector('#tabs').childElementCount");
        log.Add($"Burst 36 open, 80 switches, 36 close: {watch.Elapsed.TotalMilliseconds:F0} ms, {testSyncCount-initial} tab messages");
    }

    async Task Smoke()
    {
        var log = new List<string>();
        async Task<string> Js(string js) => await shell.CoreWebView2.ExecuteScriptAsync(js);
        async Task Preview(string name)
        {
            await Task.Delay(420);
            await using var target = File.Create(Path.Combine("preview", name + ".jpg"));
            await shell.CoreWebView2.CapturePreviewAsync(Microsoft.Web.WebView2.Core.CoreWebView2CapturePreviewImageFormat.Jpeg, target);
        }
        async Task Wait(Func<bool> done)
        {
            for (int i = 0; i < 100; i++) { if (done()) return; await Task.Delay(100); }
            throw new Exception("Timeout: " + selected.Url + " " + selected.Title);
        }
        async Task UiContrast(string mode)
        {
            foreach(var selector in new[]{"[data-go=menu]","#rail .brand","#addTab","[data-go=sidebar]","#windowKeys [data-go=quit]"})
            {
                string point=await Js("(()=>{const r=document.querySelector('"+selector+"').getBoundingClientRect();return {type:'mouseMoved',x:r.x+r.width/2,y:r.y+r.height/2}})()");
                string state="";
                for(int attempt=0;attempt<4;attempt++){
                    await shell.CoreWebView2.CallDevToolsProtocolMethodAsync("Input.dispatchMouseEvent",point);
                    await Task.Delay(255);
                    state=await Js("(()=>{const b=document.querySelector('"+selector+"'),s=getComputedStyle(b);return [b.matches(':hover'),s.backgroundColor,s.color,s.outlineStyle,s.backgroundImage]})()");
                    if(state.StartsWith("[true")&&state.Contains("rgb(255, 255, 255)"))break;
                }
                log.Add(mode+" "+selector+" "+state);
                if(!state.StartsWith("[true")||!state.Contains("rgb(255, 255, 255)"))throw new Exception("Hover contrast "+selector);
                if(selector=="#rail .brand"&&!state.Contains("rgba(0, 0, 0, 0)"))throw new Exception("Logo background");
                if(selector=="[data-go=menu]")await Preview("hover-"+mode);
            }
            await shell.CoreWebView2.CallDevToolsProtocolMethodAsync("Input.dispatchMouseEvent","{\"type\":\"mouseMoved\",\"x\":480,\"y\":135}");
        }
        try
        {
            Directory.CreateDirectory("preview");
            await Task.Delay(2180);
            await Wait(()=>cover==null);
            await startupFilter.Task;
            await VerifyShield(log);
            await Task.Delay(2400);
            Directory.CreateDirectory("preview");
            await Preview("normal");
            await Js("show('settings');document.querySelector('[data-go=about]').click()");
            for(int i=0;i<50&&await Js("document.querySelectorAll('.notice pre').length")!="5";i++)await Task.Delay(100);
            if(await Js("document.querySelectorAll('.notice pre').length")!="5")throw new Exception("Missing third-party notices");
            log.Add("Version and component notices OK");
            await Js("show('')");
            ShowGreeting(true);
            await Task.Delay(720);
            if(cover==null||Controls.GetChildIndex(cover)!=0)throw new Exception("Greeting not on top");
            using(var shot=new Bitmap(cover.Width,cover.Height)){
                cover.DrawToBitmap(shot,cover.ClientRectangle);
                shot.Save(Path.Combine("preview","welcome.jpg"),System.Drawing.Imaging.ImageFormat.Jpeg);
            }
            cover.Skip();
            if(cover!=null)throw new Exception("Skip greeting");
            log.Add("Greeting and skip OK");
            if(await Js("getComputedStyle(document.querySelector('.tab span')).display!=='none'")!="true")throw new Exception("Missing title");
            log.Add("Bevel support: "+await Js("CSS.supports('corner-shape:bevel')"));
            await Js("""
                for(const url of ['youtube.com','github.com','vk.com','web.telegram.org','unused.test']){
                  document.querySelector('#pinAdd').click();
                  document.querySelector('#pinUrl').value=url;
                  document.querySelector('[data-go=savePin]').click();
                }
                document.querySelector('#pins button:last-child').dispatchEvent(new MouseEvent('contextmenu',{bubbles:true}));
                document.querySelector('[data-go=deletePin]').click();
                document.querySelector('#pinAdd').click()
                """);
            await Preview("sidebar");
            if(await Js("document.querySelectorAll('#pins button').length")!="4")throw new Exception("Sidebar pin failed");
            await Js("document.querySelector('#shield').click()");
            await Preview("shield");
            await Js("document.querySelector('#panelClose').click();document.querySelector('#addTab').click()");
            await Wait(()=>tabs.Count==2);
            await Task.Delay(180);
            if(await Js("!!document.querySelector('#strip .tab [data-act=close]')")!="true")throw new Exception("Close button");
            await Js("document.querySelector('#strip [data-go=vtabs]').click()");
            await Task.Delay(320);
            if(await Js("!!document.querySelector('#vcol #tabs .tab [data-act=close]')")!="true")throw new Exception("Vertical tabs");
            await Preview("vtabs");
            if(await Js("document.querySelector('header').getBoundingClientRect().left>200")!="true")throw new Exception("Page beside vertical tabs");
            // A sliding panel must resize the page once, not on every animation frame.
            await Js("window.layoutSends=[];const post=chrome.webview.postMessage.bind(chrome.webview);chrome.webview.postMessage=m=>{if(m.cmd==='layout')layoutSends.push(m.arg[0]);post(m)}");
            await Js("document.querySelector('#vcol [data-go=vfold]').click()");
            await Task.Delay(420);
            if(await Js("document.querySelector('#vcol').getBoundingClientRect().width<80")!="true")throw new Exception("Folded vertical tabs");
            string sends=await Js("JSON.stringify(layoutSends)");
            log.Add("Layout while folding: "+sends);
            if(sends.Count(c=>c==',')>1)throw new Exception("Page resized during the slide: "+sends);
            await Preview("vtabs-folded");
            await Js("document.querySelector('#vcol [data-go=vfold]').click();document.querySelector('#vcol [data-go=vtabs]').click()");
            await Task.Delay(320);
            if(await Js("!!document.querySelector('#strip #tabs .tab [data-act=close]')")!="true")throw new Exception("Tabs back on top");
            log.Add("Vertical tabs OK");
            // Right-click menu and tab groups: duplicate, group, fold, close the group.
            const string rightClick="dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:160,clientY:24}))";
            await Js("document.querySelector('.tab.selected')."+rightClick);
            await Js("document.querySelector('#ctx [data-tab=duplicate]').click()");
            await Wait(()=>tabs.Count==3);
            await Js("document.querySelector('.tab.selected')."+rightClick);
            await Js("document.querySelector('#ctx [data-tab=groupNew]').click()");
            await Wait(()=>tabs.Count(t=>t.Group!="")==1);
            await Task.Delay(250);
            await Js("const n=document.querySelector('#ctx .gname');n.value='Работа';n.dispatchEvent(new Event('input',{bubbles:true}))");
            await Preview("group-menu");
            await Js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))");
            await Task.Delay(200);
            if(await Js("document.querySelector('#tabs .gchip span').textContent==='Работа'&&document.querySelectorAll('#tabs .tab.grouped').length===1&&document.querySelector('#ctx').hidden")!="true")
                throw new Exception("Tab group label");
            await Preview("groups");
            await Js("document.querySelector('#tabs .gchip').click()");
            if(await Js("document.querySelector('#tabs .gchip').getAttribute('aria-expanded')")!="\"false\"")throw new Exception("Fold tab group");
            await Js("document.querySelector('#tabs .gchip')."+rightClick);
            await Js("document.querySelector('#ctx [data-group=groupClose]').click()");
            await Wait(()=>tabs.Count==2);
            if(await Js("!document.querySelector('#tabs .gchip')")!="true")throw new Exception("Closed tab group");
            log.Add("Tab menu and groups OK");
            // Over a site the menu must stay visible: the page is swapped for its picture while the menu is open.
            Navigate(selected,"https://perf.test/menu");
            for(int j=0;j<100&&(selected.Busy||!selected.Title.Contains("Test"));j++)await Task.Delay(60);
            await Task.Delay(300);
            await Js("document.querySelector('.tab.selected')."+rightClick);
            for(int j=0;j<40&&selected.View!.Visible;j++)await Task.Delay(50);
            if(selected.View!.Visible||await Js("!document.querySelector('#still').hidden&&!document.querySelector('#ctx').hidden")!="true")
                throw new Exception("Menu over a site");
            await Preview("menu-over-page");
            await Js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))");
            for(int j=0;j<40&&!selected.View!.Visible;j++)await Task.Delay(50);
            if(!selected.View!.Visible)throw new Exception("Page back after menu");
            log.Add("Menu over a site OK");
            // Ctrl+click picks a second tab; the menu then groups both, Escape clears the pick.
            await Js("document.querySelector('.tab:not(.selected)').dispatchEvent(new MouseEvent('click',{bubbles:true,ctrlKey:true,detail:1}))");
            if(await Js("document.querySelectorAll('#tabs .tab.picked').length")!="2")throw new Exception("Pick tabs");
            await Js("document.querySelector('.tab.picked')."+rightClick);
            await Js("document.querySelector('#ctx [data-many=groupNew]').click()");
            await Wait(()=>tabs.All(t=>t.Group!="")&&tabs[0].Group==tabs[1].Group);
            await Task.Delay(200);
            if(await Js("document.querySelectorAll('#tabs .gchip').length===1&&!document.querySelector('#tabs .tab.picked')")!="true")throw new Exception("Group picked tabs");
            await Preview("picked-group");
            await Js("document.querySelector('#tabs .gchip')."+rightClick);
            await Js("document.querySelector('#ctx [data-group=groupUngroup]').click()");
            await Wait(()=>tabs.All(t=>t.Group==""));
            log.Add("Picked tabs OK");
            // New tab latency: ms from a click on "+" to the tab list arriving from C#, then to a painted frame.
            // A drag region full of tabs and buttons once stalled the window: up to 375 ms in the column, ~100 ms on top.
            const string clicker = "window.__r=null;(async()=>{const r=[];for(let i=0;i<8;i++){const before=state.tabs.length;let arrived=0;const hear=e=>{if(!arrived&&e.data.tabs&&e.data.tabs.length>before)arrived=performance.now()};chrome.webview.addEventListener('message',hear);const t0=performance.now();document.querySelector('#addTab').click();await new Promise(res=>{const tick=()=>state.tabs.length>before?requestAnimationFrame(()=>requestAnimationFrame(res)):requestAnimationFrame(tick);tick()});chrome.webview.removeEventListener('message',hear);r.push([Math.round(arrived-t0),Math.round(performance.now()-t0)]);await new Promise(res=>setTimeout(res,150));}window.__r=JSON.stringify(r)})();0";
            async Task<int> Clicks(string label){
                SelectTab(tabs[1]);await Task.Delay(400);
                await Js(clicker);
                for(int j=0;j<100&&await Js("window.__r")=="null";j++)await Task.Delay(50);
                var pairs=JsonSerializer.Deserialize<string>(await Js("window.__r"))!;
                log.Add("New tab "+label+" [reply, painted] ms: "+pairs);
                while(tabs.Count>2)CloseTab(tabs[^1]);
                await Task.Delay(300);
                return JsonSerializer.Deserialize<int[][]>(pairs)!.Max(x=>x[0]);
            }
            int slowestTop=await Clicks("top");
            await Js("document.querySelector('#strip [data-go=vtabs]').click()");await Task.Delay(400);
            int slowest=await Clicks("column");
            await Js("document.querySelector('#vcol [data-go=vtabs]').click()");await Task.Delay(400);
            if(Math.Max(slowest,slowestTop)>200)throw new Exception("New tab reply took "+slowestTop+" ms on top, "+slowest+" ms in the column");
            await Js("document.querySelector('.tab.selected').dispatchEvent(new MouseEvent('dblclick',{bubbles:true,button:0}))");
            await Wait(()=>tabs.Count==1);
            log.Add("Sidebar add / remove and double click OK");
            if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000))
            {
                var previousState = WindowState;
                WindowState = FormWindowState.Maximized;
                await Task.Delay(180);
                var result = DwmGetWindowAttribute(Handle, 33, out int maximized, sizeof(int));
                WindowState = FormWindowState.Normal;
                await Task.Delay(180);
                result |= DwmGetWindowAttribute(Handle, 33, out int normal, sizeof(int));
                if (result != 0 || normal != 2 || maximized != 1)
                    throw new Exception($"Window corners: {normal}, {maximized}, {result}");
                log.Add("DWM corners: rounded window, square maximized");
                WindowState = previousState;
            }
            await Js("""
                window.railFrames=[];
                document.querySelector('[data-go=sidebar]').click();
                const now=performance.now();
                requestAnimationFrame(function tick(){
                 railFrames.push([document.querySelector('header').getBoundingClientRect().left,document.querySelector('#rail').getBoundingClientRect().right]);
                 if(performance.now()-now<330)requestAnimationFrame(tick)
                })
                """);
            await Wait(()=>left==0);
            log.Add("Sidebar intermediate frames "+await Js("railFrames.filter(([x,y])=>x>0&&x<56&&Math.abs(x-y)<1).length"));
            await Js("document.querySelector('[data-go=sidebar]').click()");
            await Wait(()=>left==56);
            log.Add("Sidebar toggle ok");
            log.Add("Manrope ready: " + await Js("Array.from(document.fonts).some(f=>f.family==='Manrope' && f.status==='loaded')"));
            await Js("document.querySelector('[data-go=menu]').click()");
            await Preview("menu");
            await Js("document.querySelector('#panelClose').click()");
            await Task.Delay(250);
            log.Add(await Js("document.body.innerText"));
            int Processes() => engine.GetProcessInfos().Count;
            Dictionary<int, double> Sample()
            {
                var totals = new Dictionary<int, double>();
                foreach (int id in engine.GetProcessInfos().Select(p => p.ProcessId).Append(Environment.ProcessId))
                {
                    try
                    {
                        using var process = Process.GetProcessById(id);
                        totals[id] = process.TotalProcessorTime.TotalMilliseconds;
                    }
                    catch (ArgumentException) { }
                    catch (InvalidOperationException) { }
                }
                return totals;
            }
            int one = Processes();
            for (int i = 0; i < 11; i++) NewTab();
            await Task.Delay(1200);
            if(await Js("getComputedStyle(document.querySelector('.tab span')).display==='none'")!="true") throw new Exception("Overflow tabs not collapsed");
            log.Add("Automatic compact tabs OK");
            log.Add($"WebView2 processes: one blank tab {one}, twelve blank tabs {Processes()}");
            log.Add("Input focus: " + await Js("document.activeElement.id"));
            var start = Sample();
            var watch = Stopwatch.StartNew();
            await Task.Delay(5000);
            var end = Sample();
            double elapsed = watch.Elapsed.TotalMilliseconds;
            if (start.Keys.ToHashSet().SetEquals(end.Keys))
                log.Add($"Idle CPU: {end.Values.Sum() - start.Values.Sum():F1} ms over {elapsed:F1} ms, host + WebView2");
            else log.Add("CPU sample invalid, process list changed");
            foreach (var t in tabs.Skip(1).Reverse().ToArray()) CloseTab(t);
            await MeasureTabs(log);
            await Task.Delay(200);
            await Js("document.getElementById('addTab').click()");
            await Wait(() => tabs.Count == 2);
            log.Add("new tab ok");
            await Js("document.querySelector('#themeBtn').click()");
            await Preview("catalog");
            await Js("document.querySelector('[data-mode=game]').click(); document.getElementById('panelClose').click()");
            await Preview("game");
            await UiContrast("Game");
            await Js("document.querySelector('#themeBtn').click()");
            await Preview("game-panel");
            await Js("document.querySelector('[data-section=edges]').click();document.querySelector('[data-paint=flow]').click()");
            await Preview("contour");
            var before=await Js("getComputedStyle(document.querySelector('#edgePreview .stroke em')).transform");
            await Task.Delay(150);
            var after=await Js("getComputedStyle(document.querySelector('#edgePreview .stroke em')).transform");
            if(before==after)throw new Exception("Stroke stationary");
            log.Add("Outline progress "+before+" to "+after);
            if(await Js("""
                (()=>{
                    const active=()=>document.querySelector('.tab.selected .stroke');
                    const animation=active().effect;
                    if(!animation||animation.effect.getTiming().iterations!==Infinity)return false;
                    const time=animation.currentTime;
                    changeEdge("seconds",7.5);
                    if(active().effect!==animation||Math.abs(animation.currentTime-time*1.5)>20)return false;
                    changeEdge("seconds",5);
                    changeEdge("play","auto");
                    if(active().effect!==animation||!document.querySelector("#addressForm .stroke em"))return false;
                    changeEdge("play","hover");
                    const outside=[...document.querySelectorAll("#rail [data-outlined], #tools [data-outlined]")]
                        .filter(el=>!el.matches(":hover,:focus-visible"));
                    if(!outside.length||outside.some(el=>el.querySelector(".stroke em")))return false;
                    changeEdge("play","always");
                    return outside.every(el=>el.querySelector(".stroke em"));
                })()
                """)!="true")throw new Exception("Flow modes or timing failed");
            log.Add("Continuous, selective, hover and speed change OK");
            await Js("""
                document.querySelector('[data-scope=one]').click();
                document.querySelector('[data-paint=solid]').click();
                const size=document.querySelector('[data-edge=width]');size.value=3;size.dispatchEvent(new Event('input',{bubbles:true}));size.dispatchEvent(new Event('change',{bubbles:true}));
                document.querySelector('[data-section=details]').click();
                document.querySelector('[data-form=tabForm][data-variant=pill]').click();
                document.querySelector('[data-formgroup=buttons]').click();
                document.querySelector('[data-form=buttonForm][data-variant=soft]').click();
                """);
            await Preview("shapes");
            if(await Js("document.querySelector('.tab.selected .stroke')?.dataset.paint==='solid'&&document.querySelector('#addressForm .stroke')?.dataset.paint==='flow'")!="true")throw new Exception("Edge override");
            await Js("document.querySelector('[data-section=details]').click()");
            await Preview("game-forms");
            await Js("document.querySelector('[data-section=edges]').click();document.querySelector('[data-mode=normal]').click()");
            if(await Js("!!document.querySelector('.tab .stroke')")!="false")throw new Exception("Mode isolation");
            await Js("document.querySelector('[data-mode=game]').click()");
            if(await Js("document.querySelector('.tab.selected .stroke')?.dataset.paint==='solid'")!="true")throw new Exception("Switch back");
            await Js("document.querySelector('[data-section=themes]').click()");
            await Js("document.querySelector('[data-theme=\"3\"]').click();document.querySelector('#panelClose').click()");
            await Preview("sakura");
            await Js("document.querySelector('#clock').click()");
            await Preview("clock");
            await Js("document.querySelector('[data-key=seconds]').click();document.querySelector('[data-key=hour12]').click()");
            if(await Js("!!document.querySelector('#clock time em') && !!document.querySelector('#clock time sup')")!="true")
                throw new Exception("Clock format failed");
            await Js("document.querySelector('[data-key=seconds]').click();document.querySelector('[data-key=hour12]').click()");
            foreach (var face in new[] {"flip","dial","line","sun","world","glass"})
            {
                await Js($"document.querySelector('[data-clocktype={face}]').click()");
                if (await Js($"!!document.querySelector('#clock .watch.{face}')") != "true")
                    throw new Exception("Clock failed: " + face);
                if (face != "glass") await Preview("clock-" + face);
            }
            foreach(var key in new[]{"week","memo","focus","time"}){
                await Js($"document.querySelector('[data-widget={key}]').click()");
                if(key!="time")await Preview("widget-"+key);
                if(key=="focus"){
                    await Js("document.querySelector('[data-focus=toggle]').click()");
                    await Task.Delay(1200);
                    if(await Js("secondsLeft()<1500")!="true")throw new Exception("Timer");
                    await Js("document.querySelector('[data-focus=reset]').click()");
                }
            }
            await Js("document.querySelector('[data-section=walls]').click();document.querySelector('[data-scene=coast]').click()");
            if(await Js("p.theme===4&&document.documentElement.style.getPropertyValue('--a')==='#ff3737'")!="true")throw new Exception("Wrong palette");
            log.Add("Sakura to Lighthouse palette OK");
            await Preview("coast");
            await Js("document.querySelector('[data-section=themes]').click();document.querySelector('[data-theme=\"5\"]').click();document.querySelector('#panelClose').click()");
            await Preview("midnight");
            await Js("document.querySelector('#themeBtn').click(); document.querySelector('[data-theme=\"1\"]').click()");
            await Preview("stag-game");
            await Js("document.querySelector('[data-mode=normal]').click();document.getElementById('panelClose').click()");
            await Task.Delay(260);
            await UiContrast("Normal");
            await Js("document.querySelector('#themeBtn').click(); document.querySelector('[data-theme=\"2\"]').click()");
            await Wait(() => prefs.Number("theme", -1) == 2);
            log.Add("theme ok");
            await Preview("bay");
            await Js("document.querySelector('[data-section=walls]').click();document.querySelector('[data-key=linkPalette]').click(); document.querySelector('[data-scene=stag]').click()");
            await Preview("forest");
            log.Add("Independent wallpaper: " + await Js("document.querySelector('#wall img')?.getAttribute('src')"));
            await Js("document.querySelector('[data-section=details]').click(); document.querySelector('[data-key=eco]').click()");
            await Preview("details");
            log.Add("Eco mode: " + await Js("document.body.classList.contains('eco')"));
            log.Add("panel overflow: " + await Js("document.querySelector('#content').scrollWidth - document.querySelector('#content').clientWidth"));
            var original = Size;
            Size = new Size(740, 490);
            await Js("document.querySelector('[data-section=themes]').click()");
            await Preview("small");
            log.Add("Small window overflow: " + await Js("document.querySelector('#content').scrollWidth - document.querySelector('#content').clientWidth"));
            Size = original;
            string[] images = ["dusk","stag","bay","blossom","coast","midnight","aurora"];
            for (int index = 0; index < images.Length; index++)
            {
                string name = images[index];
                await Js($"document.querySelectorAll('button[data-theme]')[{index}].click()");
                string? loaded = null;
                for (int n = 0; n < 30; n++)
                {
                    await Task.Delay(50);
                    loaded = await Js("document.querySelector('#wall img')?.getAttribute('src')");
                    if (loaded == $"\"{name}.jpg\"") break;
                }
                if (loaded != $"\"{name}.jpg\"") throw new Exception("Wallpaper failed: " + name);
            }
            log.Add("All 7 theme wallpapers ok");
            await Js("document.querySelector('[data-theme=\"2\"]').click()");
            await Js("document.querySelector('[data-section=details]').click();document.querySelector('[data-key=eco]').click()");
            await Js("document.getElementById('panelClose').click()");
            await Js("document.querySelector('#search').value='example.com'; document.querySelector('#searchForm').requestSubmit()");
            await Wait(() => !selected.Busy && selected.Url.Length > 0);
            log.Add(selected.Url + " " + selected.Title);
            if (prefs.history.Count == 0) throw new Exception("No successful navigation");
            await Task.Delay(350);
            if(await Js("document.querySelector('.tab.selected span').innerText.length>0 && !document.body.classList.contains('iconTabs')")!="true")throw new Exception("Missing website title");
            await Js("document.querySelector('[data-go=sidebar]').click()");
            await Wait(()=>left==0);
            await Wait(()=>selected.View?.Left==Edge);
            await Js("document.querySelector('[data-go=sidebar]').click()");
            await Wait(()=>left==56);
            await Wait(()=>selected.View?.Left==Edge+Px(56));
            log.Add("Website tab title and rail alignment OK");
            var tab = selected;
            NewTab();
            tab.Inactive = DateTime.UtcNow.AddMinutes(-6);
            await SleepTabs();
            log.Add("suspended: " + tab.View!.CoreWebView2.IsSuspended);
            SelectTab(tab);
            log.Add("resumed: " + !tab.View.CoreWebView2.IsSuspended);
            Ui("bookmark");
            await Task.Delay(400);
            Save();
            await pendingSave;
            var saved = Prefs.Load(file);
            if(saved.options!.Value.GetProperty("pins").GetArrayLength()!=4)throw new Exception("Pins not saved");
            var design=saved.options.Value.GetProperty("outlines").GetProperty("game-0");
            if(design.GetProperty("tab").GetProperty("width").GetInt32()!=3||
               design.GetProperty("all").GetProperty("type").GetString()!="flow"||
               saved.options.Value.GetProperty("buttonForm").GetString()!="soft")throw new Exception("Design was not saved");
            log.Add("Mode isolation, persisted stroke width, animation and shapes OK");
            log.Add("saved theme " + saved.Number("theme", -1) + ", bookmarks: " +
                saved.options!.Value.GetProperty("bookmarks").GetArrayLength());
            CloseTab(tab); Reopen();
            await Wait(() => !selected.Busy && selected.Url == tab.Url);
            log.Add("restore ok");
            await MeasurePages(log);
            var form=selected;
            await form.View!.CoreWebView2.ExecuteScriptAsync("const field=document.createElement('input');document.body.append(field);field.value='draft'");
            NewTab("https://perf.test/scroll");
            var article=selected;
            await Wait(()=>!article.Busy);
            await article.View!.CoreWebView2.ExecuteScriptAsync("window.scrollTo(0,480)");
            var kept=tabs.First(t=>t.Url=="https://perf.test/1");
            kept.Keep=true;
            NewTab();
            form.Inactive=article.Inactive=kept.Inactive=DateTime.UtcNow.AddMinutes(-16);
            await SleepTabs();
            if(!article.Parked || article.View!=null || form.View==null || kept.View==null || kept.Asleep)
                throw new Exception("Tab protection check failed");
            SelectTab(article);
            await Wait(()=>!article.Busy);
            await Task.Delay(250);
            if(await article.View!.CoreWebView2.ExecuteScriptAsync("scrollY")!="480")throw new Exception("Scroll not restored");
            SelectTab(form);
            if(await form.View!.CoreWebView2.ExecuteScriptAsync("field.value==='draft'")!="true")throw new Exception("Form lost");
            log.Add("Protected form, keep, discard, restore and scroll OK");
            await selected.View!.CoreWebView2.ExecuteScriptAsync("const a=document.createElement('a');a.href=URL.createObjectURL(new Blob(['Klever']));a.download='Klever.txt';a.click();");
            await Wait(()=>prefs.transfers.Any(t=>t.status=="done"));
            var sample=prefs.transfers.First(d=>d.status=="done");
            if (File.ReadAllText(sample.path)!="Klever") throw new Exception("Download mismatch");
            log.Add("Local download ok");
            NewTab();
            await Task.Delay(300);
            Ui("bookmarks");
            await Preview("bookmarks");
            if(await Js("document.querySelectorAll('.markGrid [data-entry]').length")!="1")throw new Exception("Bookmark icons");
            await Js("""
                document.querySelector('.markGrid [data-entry]').dispatchEvent(new MouseEvent('contextmenu',{bubbles:true}));
                document.querySelector('[data-pinmark]').click()
                """);
            if(await Js("document.querySelectorAll('#pins button').length")!="5")throw new Exception("Pin from bookmark");
            log.Add("Bookmark icon and pin from bookmark OK");
            Ui("history");
            await Preview("history");
            await Js("document.querySelector('#filter').value='example';document.querySelector('#filter').dispatchEvent(new Event('input'))");
            log.Add("History filter: " + await Js("document.querySelectorAll('[data-entry]').length"));
            await Js("document.querySelector('[data-forget]').click()");
            await Wait(()=>!prefs.history.Any(v=>v.url.Contains("example.com")));
            Ui("downloads");
            await Preview("downloads");
            log.Add("Transfer cards: " + await Js("document.querySelectorAll('.transfer').length"));
            await Js("document.querySelector('[data-file=remove]').click()");
            await Wait(()=>prefs.transfers.Count==0);
            if (!File.Exists(sample.path)) throw new Exception("Download removed with record");
            log.Add("Removal only affects the list");
            log.Add("PASS");
        }
        catch (Exception ex) { log.Add(ex.ToString()); Environment.ExitCode = 1; }
        File.WriteAllLines("smoke.log", log);
        Close();
    }
}
