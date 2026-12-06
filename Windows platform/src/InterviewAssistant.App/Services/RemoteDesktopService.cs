using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;

namespace InterviewAssistant.Services;

/// <summary>
/// Explicitly-authorized, token-protected LAN remote control used by dual-device mode.
/// It never starts until the user selects Remote Control and presses Continue, and it
/// stops with the interview/exit shortcut.
/// </summary>
public sealed class RemoteDesktopService
{
    private readonly object _gate = new();
    public bool IsEnabled { get; private set; }
    public bool ShareAudio { get; private set; }

    public void Enable(bool shareAudio)
    {
        ShareAudio = shareAudio;
        IsEnabled = true;
    }

    public void Disable()
    {
        IsEnabled = false;
        ShareAudio = false;
    }

    public byte[] CaptureJpeg()
    {
        if (!IsEnabled) throw new InvalidOperationException("Remote control is not active.");
        lock (_gate)
        {
            var bounds = VirtualScreenBounds();
            var scale = Math.Min(1d, 1280d / Math.Max(1, bounds.Width));
            var outputWidth = Math.Max(1, (int)Math.Round(bounds.Width * scale));
            var outputHeight = Math.Max(1, (int)Math.Round(bounds.Height * scale));
            using var source = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format24bppRgb);
            using (var graphics = Graphics.FromImage(source))
                graphics.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, bounds.Size, CopyPixelOperation.SourceCopy);
            using var output = scale < 1
                ? new Bitmap(source, new Size(outputWidth, outputHeight))
                : new Bitmap(source);
            using var stream = new MemoryStream();
            var encoder = ImageCodecInfo.GetImageEncoders().First(item => item.FormatID == ImageFormat.Jpeg.Guid);
            using var parameters = new EncoderParameters(1);
            parameters.Param[0] = new EncoderParameter(Encoder.Quality, 58L);
            output.Save(stream, encoder, parameters);
            return stream.ToArray();
        }
    }

    public void Apply(RemoteInputCommand command)
    {
        if (!IsEnabled) throw new InvalidOperationException("Remote control is not active.");
        switch (command.Type?.ToLowerInvariant())
        {
            case "move": MovePointer(command.X, command.Y); break;
            case "down": MovePointer(command.X, command.Y); Mouse(MouseFlag(command.Button, true)); break;
            case "up": MovePointer(command.X, command.Y); Mouse(MouseFlag(command.Button, false)); break;
            case "wheel": Mouse(MOUSEEVENTF_WHEEL, command.Delta); break;
            case "key": SendKey(command); break;
            case "text": SendText(command.Text ?? ""); break;
            case "clipboard": WriteClipboard(command.Text ?? ""); break;
        }
    }

    public string ReadClipboard()
    {
        try
        {
            return System.Windows.Application.Current.Dispatcher.Invoke(() =>
                System.Windows.Clipboard.ContainsText() ? System.Windows.Clipboard.GetText() : "");
        }
        catch { return ""; }
    }

    private static void WriteClipboard(string text)
    {
        try
        {
            System.Windows.Application.Current.Dispatcher.Invoke(() => System.Windows.Clipboard.SetText(text));
        }
        catch { }
    }

    private static void MovePointer(double x, double y)
    {
        var bounds = VirtualScreenBounds();
        var px = bounds.Left + (int)Math.Round(Math.Clamp(x, 0, 1) * Math.Max(0, bounds.Width - 1));
        var py = bounds.Top + (int)Math.Round(Math.Clamp(y, 0, 1) * Math.Max(0, bounds.Height - 1));
        _ = SetCursorPos(px, py);
    }

    private static uint MouseFlag(string? button, bool down) => button?.ToLowerInvariant() switch
    {
        "right" => down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP,
        "middle" => down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP,
        _ => down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP
    };

    private static void Mouse(uint flags, int data = 0) => mouse_event(flags, 0, 0, unchecked((uint)data), UIntPtr.Zero);

    private static Rectangle VirtualScreenBounds() => new(
        GetSystemMetrics(76), GetSystemMetrics(77),
        Math.Max(1, GetSystemMetrics(78)), Math.Max(1, GetSystemMetrics(79)));

    private static void SendText(string text)
    {
        foreach (var character in text)
        {
            var inputs = new[]
            {
                KeyboardInput(character, false),
                KeyboardInput(character, true)
            };
            _ = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
        }
    }

    private static void SendKey(RemoteInputCommand command)
    {
        var key = VirtualKey(command.Key);
        if (key == 0) return;
        var modifiers = new List<ushort>();
        if (command.Ctrl) modifiers.Add(0x11);
        if (command.Alt) modifiers.Add(0x12);
        if (command.Shift) modifiers.Add(0x10);
        if (command.Meta) modifiers.Add(0x5B);
        var inputs = new List<INPUT>();
        inputs.AddRange(modifiers.Select(item => KeyInput(item, false)));
        inputs.Add(KeyInput(key, false));
        inputs.Add(KeyInput(key, true));
        inputs.AddRange(modifiers.AsEnumerable().Reverse().Select(item => KeyInput(item, true)));
        _ = SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<INPUT>());
    }

    private static ushort VirtualKey(string? key)
    {
        if (string.IsNullOrWhiteSpace(key)) return 0;
        if (key.Length == 1)
        {
            var scan = VkKeyScan(key[0]);
            return scan == -1 ? (ushort)0 : (ushort)(scan & 0xFF);
        }
        return key.ToLowerInvariant() switch
        {
            "enter" => 0x0D, "escape" => 0x1B, "backspace" => 0x08, "tab" => 0x09,
            "delete" => 0x2E, "arrowleft" => 0x25, "arrowup" => 0x26,
            "arrowright" => 0x27, "arrowdown" => 0x28, "home" => 0x24, "end" => 0x23,
            "pageup" => 0x21, "pagedown" => 0x22, "space" => 0x20,
            _ => 0
        };
    }

    public static string BuildPage(string token, bool chinese)
    {
        var title = chinese ? "局域网远程控制" : "LAN Remote Control";
        var waiting = chinese ? "等待电脑授权…" : "Waiting for desktop permission…";
        var exit = chinese ? "结束面试" : "End interview";
        var controlHint = chinese ? "点击画面开始控制；鼠标移出蓝框即释放控制。" : "Click the screen to control it; move outside the blue frame to release control.";
        return RemotePageV3.Replace("__TOKEN__", token, StringComparison.Ordinal)
            .Replace("__TITLE__", title, StringComparison.Ordinal)
            .Replace("__WAITING__", waiting, StringComparison.Ordinal)
            .Replace("__EXIT__", exit, StringComparison.Ordinal)
            .Replace("__CONTROL_HINT__", controlHint, StringComparison.Ordinal);
    }

    private const string RemotePageV3 = """
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title>
<style>*{box-sizing:border-box}html,body{margin:0;min-height:100%;background:#0c1220;color:#f7f9ff;font:15px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;overscroll-behavior:none}main{max-width:1800px;margin:auto;padding:10px}.top,.actions{display:flex;align-items:center;gap:8px}.top{justify-content:space-between}.top h2{margin:2px 0;font-size:19px}.status{color:#9eabc3}.hint{margin-top:4px;color:#71809b;font-size:12px}.screen{position:relative;margin-top:9px;background:#03060c;border:2px solid #326cff;border-radius:14px;overflow:hidden;touch-action:none;min-height:300px;display:flex;align-items:center;justify-content:center;outline:none}.screen.controlling{cursor:none;box-shadow:0 0 0 3px #326cff44}.screen img{display:block;max-width:100%;max-height:calc(100vh - 105px);object-fit:contain;user-select:none;-webkit-user-drag:none;pointer-events:none}.actions button{border:0;border-radius:10px;padding:10px 13px;background:#202c43;color:#fff;font-weight:700}.exit{background:#4a1e2a!important;color:#ffb8c3!important}.bridge{position:fixed;left:-10000px;top:-10000px;width:1px;height:1px;opacity:0}.screen:fullscreen{width:100vw;height:100vh;margin:0;border-radius:0;border-width:2px}.screen:fullscreen img{max-width:100%;max-height:100%}@media(max-width:650px){.top h2{font-size:16px}.hint{display:none}.screen{min-height:220px}}</style></head>
<body><main><div class="top"><div><h2>__TITLE__</h2><span id="status" class="status">__WAITING__</span><div class="hint">__CONTROL_HINT__</div></div><div class="actions"><button id="full" aria-label="Fullscreen">⛶</button><button class="exit" id="exit">__EXIT__</button></div></div><div id="screen" class="screen" tabindex="0"><img id="frame" alt="Desktop"></div><textarea id="bridge" class="bridge" aria-hidden="true"></textarea></main>
<script>
const token='__TOKEN__',frame=document.getElementById('frame'),screen=document.getElementById('screen'),status=document.getElementById('status'),bridge=document.getElementById('bridge');let controlling=false,lastMove=0,closed=false;
function point(e){const r=frame.getBoundingClientRect();return{x:Math.max(0,Math.min(1,(e.clientX-r.left)/Math.max(1,r.width))),y:Math.max(0,Math.min(1,(e.clientY-r.top)/Math.max(1,r.height)))}}
async function input(v){try{await fetch('/api/remote/input?token='+encodeURIComponent(token),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(v)})}catch{}}
function button(e){return e.button===2?'right':e.button===1?'middle':'left'}function activate(){controlling=true;screen.classList.add('controlling');bridge.focus({preventScroll:true})}function release(){controlling=false;screen.classList.remove('controlling');bridge.blur();screen.blur()}
screen.addEventListener('pointerdown',e=>{activate();const p=point(e);input({type:'down',x:p.x,y:p.y,button:button(e)});e.preventDefault()});screen.addEventListener('pointermove',e=>{if(!controlling||Date.now()-lastMove<25)return;lastMove=Date.now();const p=point(e);input({type:'move',x:p.x,y:p.y})});screen.addEventListener('pointerup',e=>{if(!controlling)return;const p=point(e);input({type:'up',x:p.x,y:p.y,button:button(e)});e.preventDefault()});screen.addEventListener('pointerleave',release);screen.addEventListener('contextmenu',e=>e.preventDefault());screen.addEventListener('wheel',e=>{if(!controlling)return;e.preventDefault();input({type:'wheel',delta:e.deltaY>0?-120:120})},{passive:false});
function browserKey(e){if(e.code.startsWith('Key'))return e.code.slice(3).toLowerCase();if(e.code.startsWith('Digit'))return e.code.slice(5);return({Minus:'-',Equal:'=',BracketLeft:'[',BracketRight:']',Backslash:'\\',Semicolon:';',Quote:"'",Comma:',',Period:'.',Slash:'/',Backquote:'`',Space:'space'}[e.code]||e.key)}
document.addEventListener('keydown',async e=>{if(!controlling)return;const shortcut=e.ctrlKey||e.metaKey,key=e.key.toLowerCase();if(shortcut&&key==='v')return;if(shortcut&&key==='c'){e.preventDefault();await input({type:'key',key:'c',ctrl:true});setTimeout(pullClipboard,180);return}e.preventDefault();input({type:'key',key:browserKey(e),ctrl:e.ctrlKey,alt:e.altKey,shift:e.shiftKey,meta:e.metaKey})});document.addEventListener('paste',async e=>{if(!controlling)return;const text=e.clipboardData?.getData('text/plain')||'';if(!text)return;e.preventDefault();await input({type:'clipboard',text});await input({type:'key',key:'v',ctrl:true})});
async function copyLocal(text){try{await navigator.clipboard.writeText(text);return}catch{}bridge.value=text;bridge.focus({preventScroll:true});bridge.select();try{document.execCommand('copy')}catch{}bridge.focus({preventScroll:true})}async function pullClipboard(){try{const r=await fetch('/api/remote/clipboard?token='+encodeURIComponent(token),{cache:'no-store'}),v=await r.json();await copyLocal(v.text||'')}catch{}}
async function toggleFullscreen(){try{if(document.fullscreenElement)await document.exitFullscreen();else await screen.requestFullscreen()}catch{}}document.getElementById('full').addEventListener('click',toggleFullscreen);screen.addEventListener('dblclick',toggleFullscreen);document.addEventListener('fullscreenchange',()=>{release()});
async function refresh(){if(closed)return;try{const r=await fetch('/api/remote/status?token='+encodeURIComponent(token),{cache:'no-store'}),s=await r.json();status.textContent=s.active?'Connected':'__WAITING__';if(s.active)frame.src='/api/remote/frame?token='+encodeURIComponent(token)+'&t='+Date.now()}catch{status.textContent='Offline'}setTimeout(refresh,220)}async function endSession(){closed=true;release();await fetch('/api/remote/exit?token='+encodeURIComponent(token),{method:'POST'});status.textContent='Closed'}document.getElementById('exit').addEventListener('click',endSession);refresh();
</script></body></html>
""";

    private const string RemotePageV2 = """
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title>
<style>*{box-sizing:border-box}body{margin:0;background:#0c1220;color:#f7f9ff;font:15px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;overscroll-behavior:none}main{max-width:1400px;margin:auto;padding:10px}.top,.actions,.clipActions{display:flex;align-items:center;gap:8px}.top{justify-content:space-between}.top h2{margin:4px 0;font-size:19px}.status{color:#9eabc3}.screen{position:relative;margin-top:8px;background:#03060c;border:1px solid #27334a;border-radius:12px;overflow:hidden;touch-action:none;min-height:300px;display:flex;align-items:center;justify-content:center;outline:none}.screen:focus{border-color:#326cff;box-shadow:0 0 0 2px #326cff55}.screen img{display:block;max-width:100%;max-height:calc(100vh - 205px);object-fit:contain;user-select:none;-webkit-user-drag:none}.actions button,.clipActions button{border:0;border-radius:9px;padding:9px 12px;background:#202c43;color:#fff;font-weight:700}.clipboard{display:grid;grid-template-columns:1fr auto;gap:8px;margin-top:8px}.clipboard textarea{min-height:54px;resize:vertical;border:1px solid #33425e;border-radius:10px;background:#121a2b;color:#fff;padding:9px}.clipActions{flex-direction:column;align-items:stretch}.primary{background:#326cff!important}.exit{background:#4a1e2a!important;color:#ffb8c3!important}.note{font-size:12px;color:#8391aa;margin:7px 2px 0}:fullscreen main{max-width:none;height:100vh}:fullscreen .screen{height:calc(100vh - 150px)}:fullscreen .screen img{max-width:100%;max-height:100%}@media(max-width:650px){.top h2{font-size:16px}.clipboard{grid-template-columns:1fr}.clipActions{flex-direction:row}.screen{min-height:220px}}</style></head>
<body><main><div class="top"><div><h2>__TITLE__</h2><span id="status" class="status">__WAITING__</span></div><div class="actions"><button onclick="toggleFullscreen()">⛶</button><button class="exit" onclick="endSession()">__EXIT__</button></div></div><div id="screen" class="screen" tabindex="0"><img id="frame" alt="Desktop"></div><div class="clipboard"><textarea id="clipboard" placeholder="__CLIPBOARD__"></textarea><div class="clipActions"><button class="primary" onclick="pushClipboard()">__PUSH_CLIPBOARD__</button><button onclick="pullClipboard()">__PULL_CLIPBOARD__</button></div></div><div class="note">__CONTROL_HINT__ · __AUDIO__</div></main>
<script>const token='__TOKEN__',frame=document.getElementById('frame'),screen=document.getElementById('screen'),status=document.getElementById('status'),clip=document.getElementById('clipboard');let down=false,lastMove=0,closed=false;function point(e){let r=frame.getBoundingClientRect();return{x:Math.max(0,Math.min(1,(e.clientX-r.left)/r.width)),y:Math.max(0,Math.min(1,(e.clientY-r.top)/r.height))}}async function input(v){try{await fetch('/api/remote/input?token='+encodeURIComponent(token),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(v)})}catch{}}function mouseButton(e){return e.button===2?'right':e.button===1?'middle':'left'}screen.addEventListener('pointerdown',e=>{down=true;screen.focus();screen.setPointerCapture(e.pointerId);let p=point(e);input({type:'down',x:p.x,y:p.y,button:mouseButton(e)});e.preventDefault()});screen.addEventListener('pointermove',e=>{if(Date.now()-lastMove<35)return;lastMove=Date.now();let p=point(e);input({type:'move',x:p.x,y:p.y})});screen.addEventListener('pointerup',e=>{down=false;let p=point(e);input({type:'up',x:p.x,y:p.y,button:mouseButton(e)});e.preventDefault()});screen.addEventListener('contextmenu',e=>e.preventDefault());screen.addEventListener('wheel',e=>{e.preventDefault();input({type:'wheel',delta:e.deltaY>0?-120:120})},{passive:false});screen.addEventListener('dblclick',toggleFullscreen);function browserKey(e){if(e.code.startsWith('Key'))return e.code.slice(3).toLowerCase();if(e.code.startsWith('Digit'))return e.code.slice(5);return({Minus:'-',Equal:'=',BracketLeft:'[',BracketRight:']',Backslash:'\\',Semicolon:';',Quote:"'",Comma:',',Period:'.',Slash:'/',Backquote:'`',Space:'space'}[e.code]||e.key)}function sendKey(e){return input({type:'key',key:browserKey(e),ctrl:e.ctrlKey,alt:e.altKey,shift:e.shiftKey,meta:e.metaKey})}document.addEventListener('keydown',async e=>{if(document.activeElement===clip)return;if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='v')return;if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='c'){e.preventDefault();await input({type:'key',key:'c',ctrl:true});setTimeout(pullClipboard,180);return}if(document.activeElement===screen){e.preventDefault();sendKey(e)}});document.addEventListener('paste',async e=>{if(document.activeElement===clip)return;let text=e.clipboardData?.getData('text/plain')||'';if(!text)return;e.preventDefault();await input({type:'clipboard',text});await input({type:'key',key:'v',ctrl:true})});async function pushClipboard(){await input({type:'clipboard',text:clip.value});screen.focus()}async function pullClipboard(){try{let r=await fetch('/api/remote/clipboard?token='+encodeURIComponent(token),{cache:'no-store'}),v=await r.json();clip.value=v.text||'';clip.select();try{await navigator.clipboard.writeText(clip.value)}catch{}}catch{}}function toggleFullscreen(){if(!document.fullscreenElement)document.documentElement.requestFullscreen?.();else document.exitFullscreen?.();screen.focus()}async function refresh(){if(closed)return;try{let r=await fetch('/api/remote/status?token='+encodeURIComponent(token),{cache:'no-store'}),s=await r.json();status.textContent=s.active?'Connected':'__WAITING__';if(s.active)frame.src='/api/remote/frame?token='+encodeURIComponent(token)+'&t='+Date.now()}catch{status.textContent='Offline'}setTimeout(refresh,220)}async function endSession(){closed=true;await fetch('/api/remote/exit?token='+encodeURIComponent(token),{method:'POST'});status.textContent='Closed'}refresh()</script></body></html>
""";

    private const string RemotePage = """
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title>
<style>*{box-sizing:border-box}body{margin:0;background:#0c1220;color:#f7f9ff;font:15px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;overscroll-behavior:none}main{max-width:1100px;margin:auto;padding:12px}.top{display:flex;align-items:center;justify-content:space-between;gap:12px}.top h2{margin:4px 0;font-size:20px}.status{color:#9eabc3}.screen{position:relative;margin-top:10px;background:#03060c;border:1px solid #27334a;border-radius:15px;overflow:hidden;touch-action:none;min-height:220px;display:flex;align-items:center;justify-content:center}.screen img{display:block;width:100%;height:auto;user-select:none;-webkit-user-drag:none}.keys{display:grid;grid-template-columns:repeat(5,1fr);gap:7px;margin-top:10px}button{border:0;border-radius:11px;padding:12px 8px;background:#202c43;color:#fff;font-weight:700}.type{display:flex;gap:8px;margin-top:10px}.type input{min-width:0;flex:1;border:1px solid #33425e;border-radius:11px;background:#121a2b;color:#fff;padding:12px}.primary{background:#326cff}.exit{width:100%;margin-top:10px;background:#4a1e2a;color:#ffb8c3}.note{font-size:12px;color:#8391aa;margin:8px 2px 0}</style></head>
<body><main><div class="top"><h2>__TITLE__</h2><span id="status" class="status">__WAITING__</span></div><div id="screen" class="screen"><img id="frame" alt="Desktop"></div><div class="keys"><button onclick="key('Escape')">Esc</button><button onclick="key('Tab')">Tab</button><button onclick="key('Enter')">Enter</button><button onclick="key('Backspace')">⌫</button><button onclick="key('Delete')">Del</button></div><div class="type"><input id="text" placeholder="__TYPE__"><button class="primary" onclick="sendText()">__SEND__</button></div><div class="note">__AUDIO__</div><button class="exit" onclick="endSession()">__EXIT__</button></main>
<script>const token='__TOKEN__',frame=document.getElementById('frame'),screen=document.getElementById('screen'),status=document.getElementById('status');let active=false,lastMove=0;function point(e){let r=frame.getBoundingClientRect();return{x:Math.max(0,Math.min(1,(e.clientX-r.left)/r.width)),y:Math.max(0,Math.min(1,(e.clientY-r.top)/r.height))}}async function input(v){try{await fetch('/api/remote/input?token='+encodeURIComponent(token),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(v)})}catch{}}screen.addEventListener('pointerdown',e=>{active=true;screen.setPointerCapture(e.pointerId);let p=point(e);input({type:'down',x:p.x,y:p.y,button:e.button===2?'right':'left'})});screen.addEventListener('pointermove',e=>{if(!active||Date.now()-lastMove<45)return;lastMove=Date.now();let p=point(e);input({type:'move',x:p.x,y:p.y})});screen.addEventListener('pointerup',e=>{active=false;let p=point(e);input({type:'up',x:p.x,y:p.y,button:e.button===2?'right':'left'})});screen.addEventListener('contextmenu',e=>e.preventDefault());screen.addEventListener('wheel',e=>{e.preventDefault();input({type:'wheel',delta:e.deltaY>0?-120:120})},{passive:false});function key(k){input({type:'key',key:k})}function sendText(){let el=document.getElementById('text');if(el.value){input({type:'text',text:el.value});el.value=''}}async function refresh(){try{let r=await fetch('/api/remote/status?token='+encodeURIComponent(token),{cache:'no-store'}),s=await r.json();status.textContent=s.active?'Connected':'__WAITING__';if(s.active)frame.src='/api/remote/frame?token='+encodeURIComponent(token)+'&t='+Date.now()}catch{status.textContent='Offline'}setTimeout(refresh,260)}async function endSession(){await fetch('/api/send',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({kind:'command',text:'session:exit'})});status.textContent='Closed'}refresh()</script></body></html>
""";

    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extraInfo);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern short VkKeyScan(char character);

    private const uint MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008, MOUSEEVENTF_RIGHTUP = 0x0010;
    private const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020, MOUSEEVENTF_MIDDLEUP = 0x0040;
    private const uint MOUSEEVENTF_WHEEL = 0x0800, KEYEVENTF_KEYUP = 0x0002, KEYEVENTF_UNICODE = 0x0004;

    private static INPUT KeyInput(ushort key, bool up) => new() { type = 1, U = new InputUnion { ki = new KEYBDINPUT { wVk = key, dwFlags = up ? KEYEVENTF_KEYUP : 0 } } };
    private static INPUT KeyboardInput(char character, bool up) => new() { type = 1, U = new InputUnion { ki = new KEYBDINPUT { wScan = character, dwFlags = KEYEVENTF_UNICODE | (up ? KEYEVENTF_KEYUP : 0) } } };
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint type; public InputUnion U; }
    [StructLayout(LayoutKind.Explicit)] private struct InputUnion { [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public UIntPtr dwExtraInfo; }
}

public sealed class RemoteInputCommand
{
    public string? Type { get; set; }
    public double X { get; set; }
    public double Y { get; set; }
    public string? Button { get; set; }
    public int Delta { get; set; }
    public string? Key { get; set; }
    public string? Text { get; set; }
    public bool Ctrl { get; set; }
    public bool Alt { get; set; }
    public bool Shift { get; set; }
    public bool Meta { get; set; }
}
