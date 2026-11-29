const byId = (id) => document.getElementById(id);
const root = document.documentElement;
const theme = byId('theme');
const film = byId('film');
const sticky = film.querySelector('.sticky');
const frame = byId('media-frame');
const video = byId('footage');
const track = byId('track');
const seek = byId('seek');
const lanes = byId('lanes');
const context = lanes.getContext('2d');
const play = byId('play');
const sound = byId('sound');
const camera = byId('direction-toggle');
const loading = byId('loading');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const unpinned = matchMedia('(max-width: 840px), (max-height: 690px), (prefers-reduced-motion: reduce)');
const beats = Array.from(film.querySelectorAll('.beat i'));
const hasFrameCallback = 'requestVideoFrameCallback' in video;
const clamp = (value, max = 1) => Math.min(max, Math.max(0, value));

const chapters = [
  'Start with the full frame.',
  'Bring the action forward.',
  'Return to the full composition.',
];
// Authored web demo cues. These are not input events from the native recorder.
const cursorCues = [
  [0.11, .41, .63],
  [0.22, .48, .57],
  [0.33, .51, .45],
  [0.46, .56, .52],
  [0.58, .58, .57],
];
const ramp = {
  recording: ['#3b82f6', '#1d57e6', '#93c5fd'],
  zoom: ['#f97316', '#d64c0c', '#fdba74'],
  music: ['#a21caf', '#d946ef', '#f0abfc'],
};

let manifest;
let mediaFailed = false;
let audio;
let soundtrack = false;
let duration = 0;
let presented = 0;
let wanted = 0;
let mode = 'scroll';
let dragging = null;
let visible = false;
let animation = 0;
let loadDelay = 0;
let chapter = -1;
let lastTimecode = '';
let dimensions = { start: 0, travel: 1, trackWidth: 0, frameWidth: 0, frameHeight: 0 };

function setTheme(value) {
  root.dataset.theme = value;
  theme.setAttribute('aria-label', value === 'dark' ? 'Switch to light appearance' : 'Switch to dark appearance');
  document.querySelector('meta[name="theme-color"]').content = value === 'dark' ? '#000000' : '#ffffff';
  document.dispatchEvent(new Event('lumen-theme'));
}
setTheme(root.dataset.theme);
theme.addEventListener('click', () => {
  const value = root.dataset.theme === 'dark' ? 'light' : 'dark';
  setTheme(value);
  try { localStorage.setItem('lumen-theme', value); } catch {}
});

const smooth = (value) => {
  const x = clamp(value);
  return x * x * (3 - 2 * x);
};
function timecode(seconds) {
  const tenths = Math.round(seconds * 10);
  const remainder = tenths % 600;
  return Math.floor(tenths / 600) + ':' + String(Math.floor(remainder / 10)).padStart(2, '0') + '.' + (tenths % 10);
}

function paintTimeline() {
  if (!context || dimensions.trackWidth < 4) return;
  const width = dimensions.trackWidth;
  const height = lanes.clientHeight;
  const rowHeight = height / 5;
  const ratio = Math.min(devicePixelRatio || 1, 2);
  lanes.width = Math.round(width * ratio);
  lanes.height = Math.round(height * ratio);
  context.setTransform(ratio, 0, 0, ratio, 0, 0);

  const columns = Math.floor(width / 4);
  const peaks = manifest?.score?.peaks;
  const shots = manifest?.direction || [];
  const run = (lane, column, colors) => {
    const y = Math.round(rowHeight * lane + (rowHeight - 11) / 2);
    const x = column * 4;
    colors.forEach((color, i) => {
      context.fillStyle = color;
      context.fillRect(x, y + i * 4, 3, 3);
    });
  };

  for (let column = 0; column < columns; column++) {
    const position = (column + .5) / columns;
    run(0, column, ramp.recording);
    if (shots.some(({ start, end }) => position >= start && position <= end)) {
      run(1, column, ramp.zoom);
    }
    if (!peaks?.length) continue;
    const start = Math.floor(column * peaks.length / columns);
    const end = Math.max(start + 1, Math.ceil((column + 1) * peaks.length / columns));
    const peak = Math.max(...peaks.slice(start, end));
    const layers = Math.min(Math.floor(rowHeight / 6), Math.ceil(Math.sqrt(peak) * 3));
    const center = Math.round(rowHeight * 4.5);
    for (let index = 0; index < layers; index++) {
      context.fillStyle = ramp.music[layers === 1 ? 1 : index === layers - 1 ? 2 : 0];
      context.fillRect(column * 4, center - (index + 1) * 3, 3, 2);
      context.fillRect(column * 4, center + index * 3 + 1, 3, 2);
    }
  }
}

function paintCursor(position) {
  const end = cursorCues.findIndex(([time]) => time > position);
  if (end <= 0 || reduced.matches) {
    frame.style.setProperty('--cursor-opacity', 0);
    return;
  }
  const [t0, x0, y0] = cursorCues[end - 1];
  const [t1, x1, y1] = cursorCues[end];
  const amount = smooth((position - t0) / (t1 - t0));
  frame.style.setProperty('--cursor-x', (dimensions.frameWidth * (x0 + (x1 - x0) * amount)).toFixed(2) + 'px');
  frame.style.setProperty('--cursor-y', (dimensions.frameHeight * (y0 + (y1 - y0) * amount)).toFixed(2) + 'px');
  frame.style.setProperty('--cursor-opacity', Math.min(
    smooth((position - cursorCues[0][0]) / .06),
    smooth((cursorCues.at(-1)[0] - position) / .11),
  ).toFixed(3));
}

function present(time) {
  if (!duration) return;
  presented = clamp(time, duration);
  const position = presented / duration;
  const shot = manifest?.direction[0];
  const directed = camera.getAttribute('aria-checked') === 'true';
  const focus = directed && shot
    ? smooth((position - shot.start) / .105) * (1 - smooth((position - shot.end + .11) / .11))
    : 0;
  const zoom = reduced.matches ? 1 : 1 + .37 * focus;
  frame.style.setProperty('--zoom', zoom.toFixed(4));
  sticky.style.setProperty('--bloom', focus.toFixed(4));
  sticky.style.setProperty('--position', position.toFixed(5));
  byId('head').style.setProperty('--head-x', (position * (dimensions.trackWidth - 1)).toFixed(2) + 'px');
  byId('zoom-ruler').style.setProperty('--fill', Math.round((zoom - 1) / .37 * 100) + '%');
  byId('zoom-readout').textContent = zoom.toFixed(2) + '×';
  byId('shot-name').textContent = focus > .3 && !reduced.matches ? 'Close' : 'Wide';
  paintCursor(position);

  const clock = timecode(presented);
  if (clock !== lastTimecode) {
    byId('clock').textContent = clock;
    if (dragging === null) seek.setAttribute('aria-valuetext', clock + ' of ' + timecode(duration));
    lastTimecode = clock;
  }
  if (dragging === null) seek.value = Math.round(position * 1000);
  const active = position < .17 ? 0 : position < .49 ? 1 : 2;
  if (chapter !== active) {
    chapter = active;
    byId('chapter-title').textContent = chapters[active];
    beats.forEach((beat, i) => beat.classList.toggle('active', i === active));
  }
  if (audio && !audio.paused && !audio.seeking && Math.abs(audio.currentTime - presented) > .18) {
    audio.currentTime = presented;
  }
}

function measure() {
  dimensions = {
    start: film.getBoundingClientRect().top + scrollY - (parseFloat(getComputedStyle(sticky).top) || 0),
    travel: Math.max(1, film.offsetHeight - sticky.offsetHeight),
    trackWidth: track.clientWidth,
    frameWidth: frame.clientWidth,
    frameHeight: frame.clientHeight,
  };
  paintTimeline();
  present(presented);
  scheduleSeek();
}

function commitSeek() {
  animation = 0;
  if (!duration || video.seeking || mode === 'play' || document.hidden) return;
  if (mode === 'scroll') {
    if (unpinned.matches || !visible) return;
    wanted = clamp((scrollY - dimensions.start) / dimensions.travel) * duration;
  }
  // The source is 25 fps. Quantize requests to avoid repeatedly decoding the same frame.
  const time = Math.min(duration - .02, Math.floor(wanted * 25) / 25 + .001);
  if (Math.abs(video.currentTime - time) > .018) video.currentTime = time;
}

function scheduleSeek() {
  if (!animation) animation = requestAnimationFrame(commitSeek);
}

function pausePlayback() {
  audio?.pause();
  video.pause();
}

function manualSeek(position) {
  if (!duration) return;
  mode = 'manual';
  pausePlayback();
  wanted = clamp(position) * duration;
  scheduleSeek();
}

function updatePlay() {
  const playing = !video.paused && !video.ended;
  play.setAttribute('aria-label', playing ? 'Pause recording' : 'Play recording');
  byId('play-shape').setAttribute('d', playing ? 'M5 4h4v12H5ZM12 4h4v12h-4Z' : 'M6 4 16 10 6 16Z');
}

function stopLoader() {
  clearTimeout(loadDelay);
  loading.hidden = true;
}
function startLoader() {
  clearTimeout(loadDelay);
  loadDelay = setTimeout(() => { loading.hidden = false; }, 260);
}
function showMediaError() {
  mediaFailed = true;
  stopLoader();
  byId('media-failure').hidden = false;
  for (const control of [play, camera, seek, sound]) control.disabled = true;
}

function syncSound() {
  if (!audio) return;
  if (!soundtrack || video.paused || video.ended || video.seeking || video.readyState < 3) {
    audio.pause();
    return;
  }
  if (Math.abs(audio.currentTime - video.currentTime) > .08) audio.currentTime = video.currentTime;
  audio.play().catch(() => {
    if (!video.paused && !video.seeking && audio.error) sound.disabled = true;
  });
}

function loadRecording() {
  if (mediaFailed || !Number.isFinite(video.duration) || video.duration <= 0) return;
  duration = video.duration;
  byId('duration').textContent = timecode(duration);
  for (const control of [play, seek]) control.disabled = false;
  camera.disabled = !manifest?.direction?.length;
  sound.disabled = !audio;
  measure();
}
video.addEventListener('loadedmetadata', loadRecording);
video.addEventListener('loadeddata', stopLoader);
video.addEventListener('waiting', () => {
  audio?.pause();
  startLoader();
});
video.addEventListener('seeking', startLoader);
video.addEventListener('seeked', () => {
  stopLoader();
  if (!hasFrameCallback) present(video.currentTime);
  if (mode === 'play') syncSound();
  else scheduleSeek();
});
video.addEventListener('timeupdate', () => {
  if (!hasFrameCallback) present(video.currentTime);
});
if (hasFrameCallback) {
  const onFrame = (_, { mediaTime }) => {
    present(mediaTime);
    video.requestVideoFrameCallback(onFrame);
  };
  video.requestVideoFrameCallback(onFrame);
}
video.addEventListener('play', updatePlay);
video.addEventListener('playing', () => {
  stopLoader();
  syncSound();
});
video.addEventListener('pause', () => {
  audio?.pause();
  updatePlay();
});
video.addEventListener('ended', () => {
  mode = 'manual';
  audio?.pause();
  present(duration);
  updatePlay();
});
video.addEventListener('error', showMediaError);
video.querySelector('source:last-child').addEventListener('error', showMediaError);

play.addEventListener('click', () => {
  if (!video.paused && !video.ended) {
    mode = 'manual';
    wanted = video.currentTime;
    pausePlayback();
    return;
  }
  mode = 'play';
  if (video.ended || video.currentTime >= duration - .07) video.currentTime = 0;
  video.play().catch((error) => {
    if (error.name !== 'AbortError') showMediaError();
  });
  syncSound();
});
sound.addEventListener('click', () => {
  soundtrack = !soundtrack;
  sound.setAttribute('aria-pressed', String(soundtrack));
  sound.setAttribute('aria-label', soundtrack ? 'Mute soundtrack' : 'Enable soundtrack');
  syncSound();
});
camera.addEventListener('click', () => {
  camera.setAttribute('aria-checked', String(camera.getAttribute('aria-checked') !== 'true'));
  present(presented);
});

seek.addEventListener('input', () => manualSeek(Number(seek.value) / 1000));
function dragTo(event) {
  const bounds = track.getBoundingClientRect();
  manualSeek((event.clientX - bounds.left) / bounds.width);
}
seek.addEventListener('pointerdown', (event) => {
  if (event.button !== 0 || event.pointerType === 'touch') return;
  event.preventDefault();
  seek.focus({ preventScroll: true });
  dragging = event.pointerId;
  seek.setPointerCapture(event.pointerId);
  dragTo(event);
});
seek.addEventListener('pointermove', (event) => {
  if (event.pointerId === dragging) dragTo(event);
});
for (const event of ['pointerup', 'pointercancel', 'lostpointercapture']) {
  seek.addEventListener(event, () => { dragging = null; });
}

window.addEventListener('scroll', () => {
  if (!visible || unpinned.matches || dragging !== null) return;
  if (scrollY < dimensions.start && mode !== 'scroll') return;
  mode = 'scroll';
  if (!video.paused) pausePlayback();
  scheduleSeek();
}, { passive: true });

new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  if (!visible && !video.paused) {
    mode = 'manual';
    wanted = video.currentTime;
    pausePlayback();
  }
  if (visible) scheduleSeek();
}).observe(sticky);
const resize = new ResizeObserver(measure);
resize.observe(sticky);
resize.observe(film);
resize.observe(frame);
unpinned.addEventListener('change', measure);
document.addEventListener('visibilitychange', () => {
  if (document.hidden && !video.paused) {
    mode = 'manual';
    wanted = video.currentTime;
    pausePlayback();
  } else if (!document.hidden) scheduleSeek();
});

fetch('./media/studio-demo.json')
  .then((response) => {
    if (!response.ok) throw new Error('Studio demo metadata unavailable');
    return response.json();
  })
  .then((data) => {
    manifest = data;
    if (manifest.score?.src) {
      audio = new Audio(manifest.score.src);
      audio.preload = 'none';
      audio.addEventListener('error', () => {
        sound.disabled = true;
        sound.setAttribute('aria-pressed', 'false');
        sound.setAttribute('aria-label', 'Soundtrack unavailable');
      });
    }
    if (duration) loadRecording();
    else measure();
  })
  .catch(() => {
    // The original recording and transport still work if demo metadata is unavailable.
    camera.disabled = true;
  });

const field = byId('dither-field');
const watchArt = new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting) return;
  watchArt.disconnect();
  import('./dither-field.js').then(({ mountDitherField }) => mountDitherField(field)).catch(() => {});
}, { rootMargin: '240px' });
watchArt.observe(field);
if (video.readyState >= 1) loadRecording();
if (video.error) showMediaError();
