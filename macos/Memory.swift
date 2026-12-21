import Foundation
import WebKit

extension Browser {
    func protected(_ t: Tab) -> Bool {
        t === selected || t.keep || t.busy || t.audio || t.view == nil || !operations.isEmpty || !resumes.isEmpty
            || settings["sleep"] as? Int == 0 || t.view?.cameraCaptureState != WKMediaCaptureState.none
            || t.view?.microphoneCaptureState != WKMediaCaptureState.none
    }
    func sweep() async {
        guard !sweeping else { return }
        sweeping = true
        defer { sweeping = false }
        var live = tabs.filter { $0.view != nil }.count
        for t in tabs.sorted(by: { $0.inactive < $1.inactive }) {
            guard !protected(t), let v = t.view else { continue }
            let since = t.inactive
            let age = Date().timeIntervalSince(since) / 60
            let cap = settings["limit"] as? Int ?? 4
            let drop = cap > 0 && ((live > cap && age >= 1) || age >= 15)
            let sleep = age >= Double(settings["sleep"] as? Int ?? 5)
            if drop && t.safeGET && !v.canGoBack && !v.canGoForward && web(t.url) != nil {
                if t.asleep { wake(t) }
                let position: Any? = try? await v.evaluateJavaScript(
                    """
                    (()=>{
                      if(document.readyState!=='complete'||window.opener||document.pictureInPictureElement||
                        document.querySelector('iframe,frame,object,embed,[contenteditable]:not([contenteditable=false]),[role=textbox],input[type=file],canvas'))return -1;
                      for(const m of document.querySelectorAll('audio,video'))if(!m.paused||m.srcObject)return -1;
                      for(const i of document.querySelectorAll('input,textarea,option')){
                        if(i.tagName==='OPTION'){if(i.selected!==i.defaultSelected)return -1}
                        else if(i.type!=='hidden' && (i.value!==i.defaultValue || i.checked!==i.defaultChecked || (i.type==='password' && i.value)))return -1;
                      }
                      return Math.max(0,Math.round(scrollY));
                    })()
                    """)
                guard t.view === v, !protected(t), since == t.inactive else { continue }
                if let y = position as? Int, y >= 0, t.safeGET, !v.canGoBack, !v.canGoForward,
                    cap == (settings["limit"] as? Int ?? 4)
                {
                    t.scroll = y
                    t.detach()
                    t.parked = true
                    t.asleep = false
                    live -= 1
                    sync()
                    continue
                }
            }
            if sleep && !t.asleep && !protected(t) {
                t.asleep = true
                v.removeFromSuperview()
                sync()
            }
        }
    }
}
