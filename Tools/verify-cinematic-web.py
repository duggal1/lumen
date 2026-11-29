from playwright.sync_api import sync_playwright
import time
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
    page.evaluate("scrollTo(0,document.querySelector('#film').offsetTop+600)")
    page.wait_for_timeout(1300)
    first=page.locator('video').evaluate('(v)=>v.currentTime')
    page.evaluate("scrollTo(0,document.querySelector('#film').offsetTop+1100)")
    page.wait_for_timeout(1300)
    second=page.locator('video').evaluate('(v)=>v.currentTime')
    assert second>first,(first,second)
    page.evaluate("scrollTo(0,document.querySelector('#film').offsetTop+200)")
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
