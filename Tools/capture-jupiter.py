"""Capture real Jupiter public-page footage. Never authenticate or bypass protection."""
from pathlib import Path
import json, subprocess, time, shutil
from playwright.sync_api import sync_playwright
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'web/media'
OUT.mkdir(parents=True,exist_ok=True)
URLS=['https://jupiter.darkfunnel.pro/','https://jupiter-zeta-seven.vercel.app/']
with sync_playwright() as p:
    browser=p.chromium.launch(args=['--no-sandbox'])
    context=browser.new_context(viewport={'width':1920,'height':1080},device_scale_factor=2,record_video_dir=str(OUT/'raw'),record_video_size={'width':1920,'height':1080})
    page=context.new_page()
    chosen=None
    for url in URLS:
        try:
            res=page.goto(url,wait_until='domcontentloaded',timeout=25000)
            page.wait_for_timeout(1200)
            body=page.locator('body').inner_text(timeout=10000)
            if res and res.ok and 'jupiter' in (page.title()+' '+body).lower() and not any(x in body.lower() for x in ['authentication required','vercel authentication','deployment not found','log in to vercel']):
                chosen=url;break
        except Exception as exc: print(type(exc).__name__,str(exc)[:180])
    if not chosen: raise RuntimeError('No verified public Jupiter page; refusing to capture an error/authentication page')
    page.evaluate('document.fonts.ready')
    page.wait_for_timeout(400)
    # Fresh context so the clip begins with an actual loaded page, not failed navigations.
    context.close()
    shutil.rmtree(OUT/'raw',ignore_errors=True)
    context=browser.new_context(viewport={'width':1920,'height':1080},device_scale_factor=2,record_video_dir=str(OUT/'raw'),record_video_size={'width':1920,'height':1080})
    page=context.new_page()
    recording_start=time.monotonic()
    res=page.goto(chosen,wait_until='domcontentloaded',timeout=25000)
    page.evaluate('document.fonts.ready')
    page.wait_for_timeout(700)
    page.screenshot(path=str(OUT/'jupiter-wide.jpg'),type='jpeg',quality=96)
    lead=max(0,time.monotonic()-recording_start-.25)
    events=[]
    page.mouse.move(960,540)
    page.wait_for_timeout(800)
    distance=page.evaluate('Math.max(0,Math.min(1250,document.documentElement.scrollHeight-innerHeight))')
    for i in range(1,121):
        v=i/120; q=v*v*(3-2*v)
        page.evaluate('(y)=>window.scrollTo(0,y)',distance*q)
        page.wait_for_timeout(25)
    page.wait_for_timeout(500)
    page.screenshot(path=str(OUT/'jupiter-detail.jpg'),type='jpeg',quality=96)
    page.wait_for_timeout(900)
    for i in range(1,81):
        v=i/80; q=v*v*(3-2*v)
        page.evaluate('(y)=>window.scrollTo(0,y)',distance*(1-q))
        page.wait_for_timeout(25)
    page.wait_for_timeout(800)
    raw=Path(page.video.path())
    context.close();browser.close()
for name in ['jupiter-wide','jupiter-detail']:
    path=OUT/(name+'.jpg');tmp=OUT/(name+'.webp')
    subprocess.run(['ffmpeg','-v','error','-y','-i',str(path),'-c:v','libwebp','-quality','92',str(tmp)],check=True)
    path.unlink()
    dim=subprocess.check_output(['ffprobe','-v','error','-select_streams','v:0','-show_entries','stream=width,height','-of','csv=p=0',str(tmp)],text=True).strip()
    assert dim=='3840,2160',dim
mp4=OUT/'jupiter-demo.mp4'
subprocess.run(['ffmpeg','-v','error','-y','-ss',str(lead),'-i',str(raw),'-an','-c:v','libx264','-preset','medium','-crf','17','-pix_fmt','yuv420p','-g','12','-keyint_min','12','-sc_threshold','0','-movflags','+faststart',str(mp4)],check=True)
subprocess.run(['ffmpeg','-v','error','-xerror','-i',str(mp4),'-f','null','-'],check=True)
webm=OUT/'jupiter-demo.webm'
subprocess.run(['ffmpeg','-v','error','-y','-i',str(mp4),'-an','-c:v','libvpx-vp9','-b:v','0','-crf','24','-deadline','realtime','-cpu-used','5','-g','12',str(webm)],check=True)
subprocess.run(['ffmpeg','-v','error','-xerror','-i',str(webm),'-f','null','-'],check=True)
duration=float(subprocess.check_output(['ffprobe','-v','error','-show_entries','format=duration','-of','default=nw=1:nk=1',str(mp4)],text=True))
assert duration>5
(OUT/'capture.json').write_text(json.dumps({'source':chosen,'duration':duration,'poster':[3840,2160],'video':[1920,1080],'audio':False,'events':[],'direction':[{'start':.18,'end':.88}],'directionNote':'Web presentation camera, not a native Lumen export'},indent=2))
shutil.rmtree(OUT/'raw')
print('Verified actual capture',chosen,duration,mp4.stat().st_size)
