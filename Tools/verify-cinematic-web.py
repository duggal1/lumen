from playwright.sync_api import sync_playwright
import time, threading, re
from pathlib import Path
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from functools import partial

# Match production static hosting: Python's default handler ignores Range,
# making partially buffered browser video non-seekable.
class RangeHandler(SimpleHTTPRequestHandler):
    def send_head(self):
        self.remaining = None
        request_range = self.headers.get('Range')
        if not request_range:
            return super().send_head()
        path = Path(self.translate_path(self.path))
        if not path.is_file():
            return super().send_head()
        size = path.stat().st_size
        match = re.fullmatch(r'bytes=(\d+)-(\d*)', request_range)
        if not match:
            self.send_error(416); return None
        start = int(match[1]); end = min(size-1, int(match[2]) if match[2] else size-1)
        if start > end:
            self.send_error(416); return None
        self.remaining = end-start+1
        f = path.open('rb'); f.seek(start)
        self.send_response(206)
        self.send_header('Content-Type', self.guess_type(str(path)))
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        self.send_header('Content-Length', str(self.remaining))
        self.end_headers(); return f
    def copyfile(self, source, outputfile):
        if self.remaining is None:
            return super().copyfile(source, outputfile)
        while self.remaining:
            chunk = source.read(min(65536, self.remaining))
            if not chunk: break
            outputfile.write(chunk); self.remaining -= len(chunk)

server = ThreadingHTTPServer(('127.0.0.1',8765), partial(RangeHandler,directory=str(Path(__file__).resolve().parents[1]/'web')))
threading.Thread(target=server.serve_forever,daemon=True).start()
with sync_playwright() as p:
    browser=p.chromium.launch(args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':1440,'height':900})
    errors=[]
    page.on('pageerror',lambda e:errors.append(str(e)))
    page.goto('http://127.0.0.1:8765/',wait_until='load')
    try:
        page.wait_for_function("document.querySelector('video').readyState>=2",timeout=20000)
    except Exception:
        print(page.locator('video').evaluate("(v)=>({src:v.currentSrc,state:v.readyState,network:v.networkState,error:v.error?.message,mp4:v.canPlayType('video/mp4'),webm:v.canPlayType('video/webm')})"))
        raise
    assert page.locator('video').evaluate('(v)=>v.videoWidth')==1920
    assert not errors,errors
    page.wait_for_function("document.querySelector('video').seekable.length && document.querySelector('video').seekable.end(0)>5")
    page.evaluate("scrollTo(0,document.querySelector('#film').getBoundingClientRect().top+scrollY+600)")
    page.wait_for_timeout(1300)
    first=page.locator('video').evaluate('(v)=>v.currentTime')
    page.evaluate("scrollTo(0,document.querySelector('#film').getBoundingClientRect().top+scrollY+1100)")
    page.wait_for_timeout(1300)
    second=page.locator('video').evaluate('(v)=>v.currentTime')
    assert second>first,(first,second,errors,page.evaluate("({y:scrollY,film:document.querySelector('#film').offsetHeight,compact:matchMedia('(max-width:900px),(max-height:730px)').matches,seekable:document.querySelector('video').seekable.length})"))
    page.evaluate("scrollTo(0,document.querySelector('#film').getBoundingClientRect().top+scrollY+200)")
    page.wait_for_timeout(1300)
    assert page.locator('video').evaluate('(v)=>v.currentTime')<second
    page.locator('#seek').evaluate("(el)=>{el.value=700;el.dispatchEvent(new Event('input',{bubbles:true}))}")
    page.wait_for_timeout(1000)
    assert abs(page.locator('video').evaluate('(v)=>v.currentTime/v.duration')-.7)<.08
    assert not errors,errors
    for w,h in [(390,844),(320,568)]:
        page.set_viewport_size({'width':w,'height':h})
        page.wait_for_timeout(100)
        assert page.evaluate('document.documentElement.scrollWidth<=innerWidth'),w
    page.emulate_media(reduced_motion='reduce')
    assert page.locator('.sticky').evaluate("(el)=>getComputedStyle(el).position")=='relative'
    browser.close()
print('Actual video forward/reverse scroll, scrub, compact layout and reduced motion verified')
