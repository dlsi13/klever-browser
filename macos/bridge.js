"use strict";
// WebView2-compatible transport, installed only in the bundled UI.
let receiveNative;
const chrome = {webview: {
  addEventListener(name, fn) { if (name === "message") receiveNative = fn; },
  postMessage({cmd, arg}) {
    // Only the trusted local shell reports the platform's default WebKit UA.
    if (cmd === "ready") arg = navigator.userAgent;
    window.webkit.messageHandlers.klever.postMessage({cmd, arg:arg ?? null});
  }
}};
window.kleverReceive = message => receiveNative({data:message});
window.addEventListener("error", e => chrome.webview.postMessage({cmd:"uiError",arg:e.message+" · "+e.lineno}));
window.addEventListener("unhandledrejection", e => chrome.webview.postMessage({cmd:"uiError",arg:String(e.reason)}));
