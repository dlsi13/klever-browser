import Foundation

extension Browser {
    // Run with the theme panel open. Restore the baseline for the remaining tests.
    func checkAppearance() async throws {
        try await js("window.beforeAppearance = structuredClone(p)")
        try await expect(
            "Round traffic lights across both modes, 12 shapes and compact layout",
            """
            const controls = $$('#windowKeys button').sort((a,b)=>a.offsetLeft-b.offsetLeft);
            if(controls.map(b=>b.dataset.go).join()!=='quit,min,max')return false;
            for(const game of [false,true])for(const compact of [false,true]){
              p.game=game;p.compact=compact;appearance();
              for(const shape of Object.keys(forms)){
                p[game?'buttonForm':'dayButtons']=shape;applyDesign();
                for(const b of controls){
                  const s=getComputedStyle(b);
                  if(b.offsetWidth!==(compact?12:13)||b.offsetHeight!==b.offsetWidth||
                     s.borderRadius!=='50%'||(s.cornerShape && s.cornerShape!=='round'))return false;
                }
              }
            }
            return true
            """)
        try await expect(
            "Window outlines keep circular masks and custom forms still apply elsewhere",
            """
            p.compact=false;p.buttonForm='blade';appearance();
            const original=target;target='window';changeEdge('type','gradient');target=original;
            const lines=$$('#windowKeys button .stroke');
            return lines.length===3 && lines.every(l=>getComputedStyle(l).borderRadius==='50%') &&
                   getComputedStyle($('#addTab')).borderRadius!=='50%'
            """)
        try await expect(
            "Independent palette samples and matching World clock previews",
            """
            $('[data-clocktype=world]').click();
            const samples=()=>$$('.skins i').map(i=>getComputedStyle(i).backgroundImage);
            const initial=samples();
            for(const k of ['lilac','mint','amber','ice','theme']){
              $('.skins [data-skin='+k+']').click();
              if(JSON.stringify(samples())!==JSON.stringify(initial)||
                $('.skins [aria-pressed=true]').dataset.skin!==k||p.clockSkin!==k)return false;
              const face=getComputedStyle($('#clock .world'));
              const demo=getComputedStyle($('.clocks .world'));
              if(face.backgroundColor!==demo.backgroundColor||
                getComputedStyle($('#clock .world time')).color!==getComputedStyle($('.clocks .world time')).color||
                getComputedStyle($('#clock .away')).color!==getComputedStyle($('.clocks .away')).color)return false;
            }
            return initial.length===5 && new Set(initial).size===5
            """)
        try await expect(
            "Theme follows accent and manual palette survives theme and mode changes",
            """
            const color=()=>getComputedStyle($('#clock .world time')).color;
            const before=color();switchMode(false);if(color()===before)return false;
            $('.skins [data-skin=mint]').click();const mint=color();
            $('[data-section=themes]').click();$('[data-theme="1"]').click();
            switchMode(true);$('[data-section=clock]').click();await artReady;
            return mint==='rgb(176, 255, 202)'&&color()===mint&&p.clockSkin==='mint'&&
                $('.skins [aria-pressed=true]').dataset.skin==='mint'
            """)
        await delay(310)
        try await expect(
            "World clock fits seconds, AM/PM, a long city and weekday inside its face",
            """
            const original=p.zone;p.zone='Asia/Yekaterinburg';updateClockStyle();
            const face=$('#clock .world'), stamp=face.querySelector('.stamp');
            stamp.querySelector('strong').textContent='Понедельник';
            const fits=face.scrollWidth<=face.clientWidth && face.getBoundingClientRect().right<
                $('#panel').getBoundingClientRect().left;
            p.zone=original;updateClockStyle();return fits
            """)
        await delay(300)
        try await preview("widget")
        try await expect(
            "Fixed palette on focus, week and memo",
            """
            const mint='rgb(176, 255, 202)';
            for(const widget of ['focus','week','memo']){
              $('[data-widget='+widget+']').click();
              if(getComputedStyle($('#clock .watch')).color!==mint)return false;
              if(widget==='focus'&&getComputedStyle($('.focusDemo')).color!==mint)return false;
              if(widget==='week'&&getComputedStyle($('.weekDemo .week')).color!==mint)return false;
            }
            return true
            """)
        try await js("""
            $('[data-widget=time]').click();$('[data-section=themes]').click();
            const input=$('[data-key=a]');input.value='#9b72eb';
            input.dispatchEvent(new Event('input',{bubbles:true}));
            $('[data-section=clock]').click();
            """)
        try await wait("live color input delivered without change") { self.settings["a"] as? String == "#9b72eb" }
        save()
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: dataFile)) as? Object
        let data = try JSONSerialization.data(withJSONObject: saved?["options"] as? Object ?? [:])
        try await expect(
            "Saved custom gradient and widget palette restored from the test profile",
            """
            p=loadStyle(\(String(decoding: data, as: UTF8.self)));appearance();renderStyle();
            return p.a==='#9b72eb' && p.customColors && p.clockSkin==='mint' &&
              $('.skins [aria-pressed=true]').dataset.skin==='mint' &&
              getComputedStyle($('#clock .world time')).color==='rgb(176, 255, 202)'
            """)
        try await js("p=window.beforeAppearance;delete window.beforeAppearance;appearance();renderStyle();save();await artReady")
    }
}
