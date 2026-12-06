#if os(macOS)
import AppKit
import CoreGraphics
import ScreenCaptureKit

struct RemoteInputCommand: Codable {
    var type: String?
    var x: Double = 0
    var y: Double = 0
    var button: String?
    var delta: Int = 0
    var key: String?
    var text: String?
    var ctrl = false
    var alt = false
    var shift = false
    var meta = false
}

@MainActor
final class MacRemoteDesktopService {
    private(set) var isEnabled = false
    private(set) var shareAudio = false
    var canControlInput: Bool { AXIsProcessTrusted() }

    func enable(shareAudio: Bool) {
        self.shareAudio = shareAudio
        isEnabled = true
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
    }

    func disable() {
        isEnabled = false
        shareAudio = false
    }

    func captureJPEG() async throws -> Data {
        guard isEnabled else { throw RemoteDesktopError.notEnabled }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw RemoteDesktopError.noDisplay
        }
        let scale = min(1, 1280 / max(1, CGFloat(display.width)))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(CGFloat(display.width) * scale))
        configuration.height = max(1, Int(CGFloat(display.height) * scale))
        configuration.showsCursor = true
        configuration.captureResolution = .best
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let representation = NSBitmapImageRep(cgImage: image)
        guard let data = representation.representation(using: .jpeg, properties: [.compressionFactor: 0.58]) else {
            throw RemoteDesktopError.encodingFailed
        }
        return data
    }

    func apply(_ command: RemoteInputCommand) {
        guard isEnabled, AXIsProcessTrusted() else { return }
        switch command.type?.lowercased() {
        case "move": postMouse(.mouseMoved, command: command)
        case "down": postMouse(mouseType(button: command.button, down: true), command: command)
        case "up": postMouse(mouseType(button: command.button, down: false), command: command)
        case "wheel":
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(command.delta / 120), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        case "key": postKey(command)
        case "text": postText(command.text ?? "")
        case "clipboard": setClipboard(command.text ?? "")
        default: break
        }
    }

    func clipboardText() -> String {
        NSPasteboard.general.string(forType: .string) ?? ""
    }

    private func setClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func postMouse(_ type: CGEventType, command: RemoteInputCommand) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let point = CGPoint(
            x: bounds.minX + CGFloat(min(1, max(0, command.x))) * bounds.width,
            y: bounds.minY + CGFloat(min(1, max(0, command.y))) * bounds.height
        )
        let button: CGMouseButton = command.button?.lowercased() == "right" ? .right : command.button?.lowercased() == "middle" ? .center : .left
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
    }

    private func mouseType(button: String?, down: Bool) -> CGEventType {
        switch button?.lowercased() {
        case "right": return down ? .rightMouseDown : .rightMouseUp
        case "middle": return down ? .otherMouseDown : .otherMouseUp
        default: return down ? .leftMouseDown : .leftMouseUp
        }
    }

    private func postKey(_ command: RemoteInputCommand) {
        guard let code = keyCode(for: command.key) else { return }
        var flags: CGEventFlags = []
        if command.ctrl { flags.insert(.maskControl) }
        if command.alt { flags.insert(.maskAlternate) }
        if command.shift { flags.insert(.maskShift) }
        if command.meta { flags.insert(.maskCommand) }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private func postText(_ text: String) {
        var values = Array(text.utf16)
        values.withUnsafeMutableBufferPointer { buffer in
            guard let address = buffer.baseAddress, !buffer.isEmpty else { return }
            let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
            down?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: address)
            down?.post(tap: .cghidEventTap)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
            up?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: address)
            up?.post(tap: .cghidEventTap)
        }
    }

    private func keyCode(for key: String?) -> CGKeyCode? {
        guard let key else { return nil }
        switch key.lowercased() {
        case "a": return 0
        case "s": return 1
        case "d": return 2
        case "f": return 3
        case "h": return 4
        case "g": return 5
        case "z": return 6
        case "x": return 7
        case "c": return 8
        case "v": return 9
        case "b": return 11
        case "q": return 12
        case "w": return 13
        case "e": return 14
        case "r": return 15
        case "y": return 16
        case "t": return 17
        case "1": return 18
        case "2": return 19
        case "3": return 20
        case "4": return 21
        case "6": return 22
        case "5": return 23
        case "=": return 24
        case "9": return 25
        case "7": return 26
        case "-": return 27
        case "8": return 28
        case "0": return 29
        case "]": return 30
        case "o": return 31
        case "u": return 32
        case "[": return 33
        case "i": return 34
        case "p": return 35
        case "l": return 37
        case "j": return 38
        case "'": return 39
        case "k": return 40
        case ";": return 41
        case "\\": return 42
        case ",": return 43
        case "/": return 44
        case "n": return 45
        case "m": return 46
        case ".": return 47
        case "`": return 50
        case "enter": return 36
        case "tab": return 48
        case "space": return 49
        case "backspace": return 51
        case "escape": return 53
        case "delete": return 117
        case "home": return 115
        case "end": return 119
        case "pageup": return 116
        case "pagedown": return 121
        case "arrowleft": return 123
        case "arrowright": return 124
        case "arrowdown": return 125
        case "arrowup": return 126
        default: return nil
        }
    }

    static func webPage(token: String, chinese: Bool) -> String {
        let values = chinese
            ? ("局域网远程控制", "等待电脑授权…", "结束面试", "点击画面开始控制；鼠标移出蓝框即释放控制。", "请在系统设置中允许 InterviewAssistant 使用“辅助功能”，然后完全退出并重新打开 App。")
            : ("LAN Remote Control", "Waiting for desktop permission…", "End interview", "Click the screen to control it; move outside the blue frame to release control.", "Allow InterviewAssistant in System Settings > Privacy & Security > Accessibility, then fully quit and reopen the app.")
        return pageV3
            .replacingOccurrences(of: "__TOKEN__", with: token)
            .replacingOccurrences(of: "__TITLE__", with: values.0)
            .replacingOccurrences(of: "__WAITING__", with: values.1)
            .replacingOccurrences(of: "__EXIT__", with: values.2)
            .replacingOccurrences(of: "__CONTROL_HINT__", with: values.3)
            .replacingOccurrences(of: "__PERMISSION__", with: values.4)
    }

    private static let pageV3 = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title>
    <style>*{box-sizing:border-box}html,body{margin:0;min-height:100%;background:#0c1220;color:#f7f9ff;font:15px -apple-system,BlinkMacSystemFont,sans-serif;overscroll-behavior:none}main{max-width:1800px;margin:auto;padding:10px}.top,.actions{display:flex;align-items:center;gap:8px}.top{justify-content:space-between}.top h2{margin:2px 0;font-size:19px}.status{color:#9eabc3}.hint{margin-top:4px;color:#71809b;font-size:12px}.screen{position:relative;margin-top:9px;background:#03060c;border:2px solid #326cff;border-radius:14px;overflow:hidden;touch-action:none;min-height:300px;display:flex;align-items:center;justify-content:center;outline:none}.screen.controlling{cursor:none;box-shadow:0 0 0 3px #326cff44}.screen img{display:block;max-width:100%;max-height:calc(100vh - 105px);object-fit:contain;user-select:none;-webkit-user-drag:none;pointer-events:none}.actions button{border:0;border-radius:10px;padding:10px 13px;background:#202c43;color:#fff;font-weight:700}.exit{background:#4a1e2a!important;color:#ffb8c3!important}.bridge{position:fixed;left:-10000px;top:-10000px;width:1px;height:1px;opacity:0}.screen:fullscreen{width:100vw;height:100vh;margin:0;border-radius:0;border-width:2px}.screen:fullscreen img{max-width:100%;max-height:100%}@media(max-width:650px){.top h2{font-size:16px}.hint{display:none}.screen{min-height:220px}}
    </style></head><body><main><div class="top"><div><h2>__TITLE__</h2><span id="status" class="status">__WAITING__</span><div class="hint">__CONTROL_HINT__</div></div><div class="actions"><button id="full" aria-label="Fullscreen">⛶</button><button class="exit" id="exit">__EXIT__</button></div></div><div id="screen" class="screen" tabindex="0"><img id="frame" alt="Desktop"></div><textarea id="bridge" class="bridge" aria-hidden="true"></textarea></main>
    <script>
    const token='__TOKEN__',frame=document.getElementById('frame'),screen=document.getElementById('screen'),status=document.getElementById('status'),bridge=document.getElementById('bridge');let controlling=false,lastMove=0,closed=false,inputReady=false;
    function point(e){const r=frame.getBoundingClientRect();return{x:Math.max(0,Math.min(1,(e.clientX-r.left)/Math.max(1,r.width))),y:Math.max(0,Math.min(1,(e.clientY-r.top)/Math.max(1,r.height)))}}
    async function input(v){if(!inputReady)return;try{await fetch('/remote/input?token='+encodeURIComponent(token),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(v)})}catch{}}
    function button(e){return e.button===2?'right':e.button===1?'middle':'left'}
    function activate(){if(!inputReady)return;controlling=true;screen.classList.add('controlling');bridge.focus({preventScroll:true})}
    function release(){controlling=false;screen.classList.remove('controlling');bridge.blur();screen.blur()}
    screen.addEventListener('pointerdown',e=>{activate();if(!controlling)return;const p=point(e);input({type:'down',x:p.x,y:p.y,button:button(e)});e.preventDefault()});
    screen.addEventListener('pointermove',e=>{if(!controlling||Date.now()-lastMove<25)return;lastMove=Date.now();const p=point(e);input({type:'move',x:p.x,y:p.y})});
    screen.addEventListener('pointerup',e=>{if(!controlling)return;const p=point(e);input({type:'up',x:p.x,y:p.y,button:button(e)});e.preventDefault()});
    screen.addEventListener('pointerleave',release);screen.addEventListener('contextmenu',e=>e.preventDefault());
    screen.addEventListener('wheel',e=>{if(!controlling)return;e.preventDefault();input({type:'wheel',delta:e.deltaY>0?-120:120})},{passive:false});
    function browserKey(e){if(e.code.startsWith('Key'))return e.code.slice(3).toLowerCase();if(e.code.startsWith('Digit'))return e.code.slice(5);return({Minus:'-',Equal:'=',BracketLeft:'[',BracketRight:']',Backslash:'\\\\',Semicolon:';',Quote:"'",Comma:',',Period:'.',Slash:'/',Backquote:'`',Space:'space'}[e.code]||e.key)}
    document.addEventListener('keydown',async e=>{if(!controlling)return;const shortcut=e.ctrlKey||e.metaKey,key=e.key.toLowerCase();if(shortcut&&key==='v')return;if(shortcut&&key==='c'){e.preventDefault();await input({type:'key',key:'c',meta:true});setTimeout(pullClipboard,180);return}e.preventDefault();input({type:'key',key:browserKey(e),ctrl:e.ctrlKey,alt:e.altKey,shift:e.shiftKey,meta:e.metaKey})});
    document.addEventListener('paste',async e=>{if(!controlling)return;const text=e.clipboardData?.getData('text/plain')||'';if(!text)return;e.preventDefault();await input({type:'clipboard',text});await input({type:'key',key:'v',meta:true})});
    async function copyLocal(text){try{await navigator.clipboard.writeText(text);return}catch{}bridge.value=text;bridge.focus({preventScroll:true});bridge.select();try{document.execCommand('copy')}catch{}bridge.focus({preventScroll:true})}
    async function pullClipboard(){try{const r=await fetch('/remote/clipboard?token='+encodeURIComponent(token),{cache:'no-store'}),v=await r.json();await copyLocal(v.text||'')}catch{}}
    async function toggleFullscreen(){try{if(document.fullscreenElement)await document.exitFullscreen();else await screen.requestFullscreen()}catch{}}
    document.getElementById('full').addEventListener('click',toggleFullscreen);screen.addEventListener('dblclick',toggleFullscreen);document.addEventListener('fullscreenchange',release);
    async function refresh(){if(closed)return;try{const r=await fetch('/remote/status?token='+encodeURIComponent(token),{cache:'no-store'}),s=await r.json();inputReady=s.inputReady!==false;status.textContent=!s.active?'__WAITING__':inputReady?'Connected':'__PERMISSION__';if(s.active)frame.src='/remote/frame?token='+encodeURIComponent(token)+'&t='+Date.now()}catch{status.textContent='Offline'}setTimeout(refresh,220)}
    async function endSession(){closed=true;release();await fetch('/remote/exit?token='+encodeURIComponent(token),{method:'POST'});status.textContent='Closed'}document.getElementById('exit').addEventListener('click',endSession);refresh();
    </script></body></html>
    """

    private static let pageV2 = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title><style>*{box-sizing:border-box}body{margin:0;background:#0c1220;color:#f7f9ff;font:15px -apple-system,BlinkMacSystemFont,sans-serif;overscroll-behavior:none}main{max-width:1400px;margin:auto;padding:10px}.top,.actions,.clipActions{display:flex;align-items:center;gap:8px}.top{justify-content:space-between}.top h2{margin:4px 0;font-size:19px}.status{color:#9eabc3}.screen{position:relative;margin-top:8px;background:#03060c;border:1px solid #27334a;border-radius:12px;overflow:hidden;touch-action:none;min-height:300px;display:flex;align-items:center;justify-content:center;outline:none}.screen:focus{border-color:#326cff;box-shadow:0 0 0 2px #326cff55}.screen img{display:block;max-width:100%;max-height:calc(100vh - 205px);object-fit:contain;user-select:none;-webkit-user-drag:none}.actions button,.clipActions button{border:0;border-radius:9px;padding:9px 12px;background:#202c43;color:#fff;font-weight:700}.clipboard{display:grid;grid-template-columns:1fr auto;gap:8px;margin-top:8px}.clipboard textarea{min-height:54px;resize:vertical;border:1px solid #33425e;border-radius:10px;background:#121a2b;color:#fff;padding:9px}.clipActions{flex-direction:column;align-items:stretch}.primary{background:#326cff!important}.exit{background:#4a1e2a!important;color:#ffb8c3!important}.note{font-size:12px;color:#8391aa;margin:7px 2px 0}:fullscreen main{max-width:none;height:100vh}:fullscreen .screen{height:calc(100vh - 150px)}:fullscreen .screen img{max-width:100%;max-height:100%}@media(max-width:650px){.top h2{font-size:16px}.clipboard{grid-template-columns:1fr}.clipActions{flex-direction:row}.screen{min-height:220px}}</style></head><body><main><div class="top"><div><h2>__TITLE__</h2><span id="status" class="status">__WAITING__</span></div><div class="actions"><button onclick="toggleFullscreen()">⛶</button><button class="exit" onclick="endSession()">__EXIT__</button></div></div><div id="screen" class="screen" tabindex="0"><img id="frame" alt="Desktop"></div><div class="clipboard"><textarea id="clipboard" placeholder="__CLIPBOARD__"></textarea><div class="clipActions"><button class="primary" onclick="pushClipboard()">__PUSH_CLIPBOARD__</button><button onclick="pullClipboard()">__PULL_CLIPBOARD__</button></div></div><div class="note">__CONTROL_HINT__ · __AUDIO__</div></main><script>const token='__TOKEN__',frame=document.getElementById('frame'),screen=document.getElementById('screen'),status=document.getElementById('status'),clip=document.getElementById('clipboard');let lastMove=0,closed=false;function point(e){let r=frame.getBoundingClientRect();return{x:Math.max(0,Math.min(1,(e.clientX-r.left)/r.width)),y:Math.max(0,Math.min(1,(e.clientY-r.top)/r.height))}}async function input(v){try{await fetch('/remote/input?token='+encodeURIComponent(token),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(v)})}catch{}}function mouseButton(e){return e.button===2?'right':e.button===1?'middle':'left'}screen.addEventListener('pointerdown',e=>{screen.focus();screen.setPointerCapture(e.pointerId);let p=point(e);input({type:'down',x:p.x,y:p.y,button:mouseButton(e)});e.preventDefault()});screen.addEventListener('pointermove',e=>{if(Date.now()-lastMove<35)return;lastMove=Date.now();let p=point(e);input({type:'move',x:p.x,y:p.y})});screen.addEventListener('pointerup',e=>{let p=point(e);input({type:'up',x:p.x,y:p.y,button:mouseButton(e)});e.preventDefault()});screen.addEventListener('contextmenu',e=>e.preventDefault());screen.addEventListener('wheel',e=>{e.preventDefault();input({type:'wheel',delta:e.deltaY>0?-120:120})},{passive:false});screen.addEventListener('dblclick',toggleFullscreen);function browserKey(e){if(e.code.startsWith('Key'))return e.code.slice(3).toLowerCase();if(e.code.startsWith('Digit'))return e.code.slice(5);return({Minus:'-',Equal:'=',BracketLeft:'[',BracketRight:']',Backslash:'\\\\',Semicolon:';',Quote:"'",Comma:',',Period:'.',Slash:'/',Backquote:'`',Space:'space'}[e.code]||e.key)}function sendKey(e){return input({type:'key',key:browserKey(e),ctrl:e.ctrlKey,alt:e.altKey,shift:e.shiftKey,meta:e.metaKey})}document.addEventListener('keydown',async e=>{if(document.activeElement===clip)return;if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='v')return;if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='c'){e.preventDefault();await input({type:'key',key:'c',meta:true});setTimeout(pullClipboard,180);return}if(document.activeElement===screen){e.preventDefault();sendKey(e)}});document.addEventListener('paste',async e=>{if(document.activeElement===clip)return;let text=e.clipboardData?.getData('text/plain')||'';if(!text)return;e.preventDefault();await input({type:'clipboard',text});await input({type:'key',key:'v',meta:true})});async function pushClipboard(){await input({type:'clipboard',text:clip.value});screen.focus()}async function pullClipboard(){try{let r=await fetch('/remote/clipboard?token='+encodeURIComponent(token),{cache:'no-store'}),v=await r.json();clip.value=v.text||'';clip.select();try{await navigator.clipboard.writeText(clip.value)}catch{}}catch{}}function toggleFullscreen(){if(!document.fullscreenElement)document.documentElement.requestFullscreen?.();else document.exitFullscreen?.();screen.focus()}async function refresh(){if(closed)return;try{let r=await fetch('/remote/status?token='+encodeURIComponent(token),{cache:'no-store'}),s=await r.json();status.textContent=s.active?'Connected':'__WAITING__';if(s.active)frame.src='/remote/frame?token='+encodeURIComponent(token)+'&t='+Date.now()}catch{status.textContent='Offline'}setTimeout(refresh,220)}async function endSession(){closed=true;await fetch('/remote/exit?token='+encodeURIComponent(token),{method:'POST'});status.textContent='Closed'}refresh()</script></body></html>
    """

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title><style>*{box-sizing:border-box}body{margin:0;background:#0c1220;color:#f7f9ff;font:15px -apple-system,BlinkMacSystemFont,sans-serif;overscroll-behavior:none}main{max-width:1100px;margin:auto;padding:12px}.top{display:flex;align-items:center;justify-content:space-between;gap:12px}.top h2{margin:4px 0;font-size:20px}.status{color:#9eabc3}.screen{position:relative;margin-top:10px;background:#03060c;border:1px solid #27334a;border-radius:15px;overflow:hidden;touch-action:none;min-height:220px;display:flex;align-items:center;justify-content:center}.screen img{display:block;width:100%;height:auto;user-select:none;-webkit-user-drag:none}.keys{display:grid;grid-template-columns:repeat(5,1fr);gap:7px;margin-top:10px}button{border:0;border-radius:11px;padding:12px 8px;background:#202c43;color:#fff;font-weight:700}.type{display:flex;gap:8px;margin-top:10px}.type input{min-width:0;flex:1;border:1px solid #33425e;border-radius:11px;background:#121a2b;color:#fff;padding:12px}.primary{background:#326cff}.exit{width:100%;margin-top:10px;background:#4a1e2a;color:#ffb8c3}.note{font-size:12px;color:#8391aa;margin:8px 2px 0}</style></head><body><main><div class="top"><h2>__TITLE__</h2><span id="status" class="status">__WAITING__</span></div><div id="screen" class="screen"><img id="frame" alt="Desktop"></div><div class="keys"><button onclick="key('Escape')">Esc</button><button onclick="key('Tab')">Tab</button><button onclick="key('Enter')">Enter</button><button onclick="key('Backspace')">⌫</button><button onclick="key('Delete')">Del</button></div><div class="type"><input id="text" placeholder="__TYPE__"><button class="primary" onclick="sendText()">__SEND__</button></div><div class="note">__AUDIO__</div><button class="exit" onclick="endSession()">__EXIT__</button></main><script>const token='__TOKEN__',frame=document.getElementById('frame'),screen=document.getElementById('screen'),status=document.getElementById('status');let active=false,lastMove=0;function point(e){let r=frame.getBoundingClientRect();return{x:Math.max(0,Math.min(1,(e.clientX-r.left)/r.width)),y:Math.max(0,Math.min(1,(e.clientY-r.top)/r.height))}}async function input(v){try{await fetch('/remote/input?token='+encodeURIComponent(token),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(v)})}catch{}}screen.addEventListener('pointerdown',e=>{active=true;screen.setPointerCapture(e.pointerId);let p=point(e);input({type:'down',x:p.x,y:p.y,button:e.button===2?'right':'left'})});screen.addEventListener('pointermove',e=>{if(!active||Date.now()-lastMove<45)return;lastMove=Date.now();let p=point(e);input({type:'move',x:p.x,y:p.y})});screen.addEventListener('pointerup',e=>{active=false;let p=point(e);input({type:'up',x:p.x,y:p.y,button:e.button===2?'right':'left'})});screen.addEventListener('contextmenu',e=>e.preventDefault());screen.addEventListener('wheel',e=>{e.preventDefault();input({type:'wheel',delta:e.deltaY>0?-120:120})},{passive:false});function key(k){input({type:'key',key:k})}function sendText(){let el=document.getElementById('text');if(el.value){input({type:'text',text:el.value});el.value=''}}async function refresh(){try{let r=await fetch('/remote/status?token='+encodeURIComponent(token),{cache:'no-store'}),s=await r.json();status.textContent=s.active?'Connected':'__WAITING__';if(s.active)frame.src='/remote/frame?token='+encodeURIComponent(token)+'&t='+Date.now()}catch{status.textContent='Offline'}setTimeout(refresh,260)}async function endSession(){await fetch('/remote/exit?token='+encodeURIComponent(token),{method:'POST'});status.textContent='Closed'}refresh()</script></body></html>
    """
}

enum RemoteDesktopError: Error {
    case notEnabled
    case noDisplay
    case encodingFailed
}
#endif
