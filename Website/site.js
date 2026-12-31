// Native controls remain available without JavaScript. The chapter links also
// work independently as media fragment URLs when opened in a separate tab.
const movie = document.querySelector('#movie');
const play = document.querySelector('.play');
const chapters = [...document.querySelectorAll('.chapters [data-seek]')];
const videoError = document.querySelector('.video-error');
let pendingTime = 0;

function seekToChapter() {
  movie.currentTime = pendingTime;
}

function reportError() {
  play.hidden = true;
  videoError.hidden = false;
}

play.hidden = false;
movie.addEventListener('play', () => { play.hidden = true; });
movie.addEventListener('ended', () => { play.hidden = false; });
movie.addEventListener('error', reportError);
movie.querySelector('source').addEventListener('error', reportError);
movie.addEventListener('timeupdate', () => {
  const time = movie.currentTime;
  chapters.forEach((link, index) => {
    const next = chapters[index + 1];
    const endTime = next ? Number(next.dataset.seek) : 28;
    if (time >= Number(link.dataset.seek) && time < endTime) {
      link.setAttribute('aria-current', 'time');
    } else {
      link.removeAttribute('aria-current');
    }
  });
});

document.querySelectorAll('[data-seek]').forEach(link => {
  link.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    pendingTime = Number(link.dataset.seek);
    if (movie.readyState > 0) seekToChapter();
    else movie.addEventListener('loadedmetadata', seekToChapter, { once: true });
    movie.focus({ preventScroll: true });
    movie.scrollIntoView({ block: 'center' });
    movie.play().catch(error => {
      if (error.name === 'NotAllowedError') play.hidden = false;
      else if (error.name !== 'AbortError') reportError();
    });
  });
});

const copy = document.querySelector('.command button');
const command = document.querySelector('.command code');
const statusText = document.querySelector('.copy-status');
copy.hidden = false;
copy.addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText(command.textContent);
    statusText.textContent = 'Build command copied.';
  } catch {
    // Local file previews may deny Clipboard API access.
    const range = document.createRange();
    range.selectNodeContents(command);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    statusText.textContent = 'Command selected. Use ⌘C or Ctrl+C to copy it.';
  }
});

// Show native controls until this enhancement has loaded. Respect a manual
// pause across scrolling, tab changes and playback of the longer film.
function setupZoomExample() {
  const frame = document.querySelector('#zoom-player');
  const video = document.querySelector('#zoom-video');
  const bar = frame.querySelector('.transport');
  const toggle = document.querySelector('#zoom-toggle');
  const expand = document.querySelector('#expand');
  const scrub = document.querySelector('#zoom-scrub');
  const clock = document.querySelector('#zoom-time');
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');
  const cinema = document.querySelector('#cinematic');
  let wanted = !reduced.matches;
  let inView = false;
  let failed = false;
  video.muted = true;
  function updateTime() {
    const duration = Number.isFinite(video.duration) ? video.duration : 11;
    const time = video.currentTime;
    clock.textContent = '0:' + String(Math.floor(time)).padStart(2, '0');
    scrub.max = duration;
    scrub.value = time;
    scrub.style.setProperty('--played', (100 * time / duration) + '%');
    scrub.setAttribute('aria-valuetext', time.toFixed(1) + ' seconds of ' + duration);
  }
  function updateState() {
    toggle.classList.toggle('playing', !video.paused);
    toggle.setAttribute('aria-label', video.paused ? 'Play zoom example' : 'Pause zoom example');
  }
  function error() {
    failed = true;
    bar.hidden = true;
    document.querySelector('.zoom-error').hidden = false;
  }
  function start() {
    video.play().catch(e => {
      if (e.name === 'NotAllowedError') wanted = false;
      else if (e.name !== 'AbortError') error();
      updateState();
    });
  }
  function sync() {
    if (wanted && inView && !document.hidden && movie.paused && cinema.paused && !failed) start();
    else video.pause();
  }
  function choosePlayback() {
    wanted = video.paused;
    if (wanted) {
      movie.pause();
      start();
    } else video.pause();
  }
  toggle.addEventListener('click', choosePlayback);
  video.addEventListener('click', choosePlayback);
  video.addEventListener('play', updateState);
  video.addEventListener('pause', updateState);
  video.addEventListener('error', error);
  video.querySelector('source').addEventListener('error', error);
  video.addEventListener('timeupdate', updateTime);
  video.addEventListener('loadedmetadata', updateTime);
  scrub.addEventListener('input', () => {
    video.currentTime = Number(scrub.value);
    updateTime();
  });
  if (document.fullscreenEnabled && frame.requestFullscreen) {
    expand.hidden = false;
    expand.addEventListener('click', async () => {
      try {
        if (document.fullscreenElement === frame) await document.exitFullscreen();
        else await frame.requestFullscreen();
      } catch {
        video.controls = true;
        bar.hidden = true;
      }
    });
    document.addEventListener('fullscreenchange', () => {
      const full = document.fullscreenElement === frame;
      expand.classList.toggle('expanded', full);
      expand.setAttribute('aria-label', full ? 'Exit full screen' : 'Enter full screen');
    });
  } else if (video.webkitEnterFullscreen) {
    expand.hidden = false;
    expand.addEventListener('click', () => video.webkitEnterFullscreen());
  }
  reduced.addEventListener('change', () => {
    if (reduced.matches) { wanted = false; sync(); }
  });
  document.addEventListener('visibilitychange', sync);
  cinema.addEventListener('play', sync);
  movie.addEventListener('play', sync);
  movie.addEventListener('pause', sync);
  const observer = new IntersectionObserver(([entry]) => {
    inView = entry.isIntersecting && entry.intersectionRatio >= .08;
    sync();
  }, { threshold: [.08] });
  observer.observe(frame);
  video.controls = false;
  bar.hidden = false;
  updateState();
  updateTime();
  if (video.error) error();
}
setupZoomExample();

// The launch film always owns the soundtrack, playback state and 15-second
// clock. Switching only changes the picture. Never seek or reload the master
// from a view selector, even if the companion is buffering or still seeking.
function setupCinema() {
  const stage = document.querySelector('#cinema');
  const master = stage.querySelector('#cinematic');
  const companion = stage.querySelector('#overlay');
  const watch = document.querySelector('.actions .watch');
  const listen = stage.querySelector('#listen');
  const sound = stage.querySelector('#sound');
  const cc = stage.querySelector('#cc');
  const seek = stage.querySelector('#film-time');
  const elapsed = stage.querySelector('#elapsed');
  const theater = stage.querySelector('#theater');
  const notice = stage.querySelector('[role=status]');
  const group = stage.querySelector('[role=group]');
  const choices = [...group.querySelectorAll('button')];
  const example = document.querySelector('#zoom-video');
  let overlay = false;
  let stalled = false;
  let syncing = false;
  let captions = true;
  const clock = t => '0:' + String(Math.floor(t)).padStart(2, '0');

  function message(text) {
    notice.textContent = text;
    notice.hidden = !text;
  }
  function label() {
    const muted = master.muted || master.volume === 0;
    listen.querySelector('span').textContent = master.paused
      ? (master.currentTime > 0 ? 'Resume' : muted ? 'Play' : 'Play with sound') : 'Pause';
    listen.querySelector('path').setAttribute('d', master.paused
      ? 'M3 1.5 16 9 3 16.5Z' : 'M2 2h5v14H2zm9 0h5v14h-5z');
    sound.classList.toggle('muted', muted);
    sound.title = muted ? 'Unmute demo' : 'Mute demo';
    sound.setAttribute('aria-label', sound.title);
  }
  function setCaptions() {
    for (const video of [master, companion]) {
      if (video.textTracks[0]) video.textTracks[0].mode = captions ? 'showing' : 'disabled';
    }
    cc.setAttribute('aria-pressed', String(captions));
  }
  function select(useOverlay) {
    overlay = useOverlay;
    const name = overlay ? 'overlay' : 'cinematic';
    watch.setAttribute('aria-controls', name);
    watch.href = (overlay ? companion : master).querySelector('source').src;
    choices.forEach(button => button.setAttribute('aria-pressed',
      String(button.getAttribute('aria-controls') === name)));
    message('');
    if (!overlay) {
      stage.dataset.view = 'cinematic';
      companion.pause();
    } else {
      // A paused selection at zero can use the poster immediately.
      if (master.paused && !master.currentTime) stage.dataset.view = 'overlay';
      syncPicture();
    }
  }
  function failedView() {
    if (!overlay) return;
    select(false);
    message('Camera view unavailable. The launch film is still selected.');
  }
  function syncPicture() {
    if (!overlay) return;
    if (companion.error) return failedView();
    if (companion.readyState < 1) {
      if (!companion.networkState || companion.networkState === 1) companion.load();
      return;
    }
    const paused = master.paused || stalled || master.seeking;
    if (paused) companion.pause();
    if (companion.seeking) return;
    const delta = Math.abs(companion.currentTime - master.currentTime);
    if (delta > (paused ? .012 : .065)) {
      companion.currentTime = master.currentTime;
      // Start decoding in the same gesture. Waiting for another seeked event
      // before playing can chase a moving clock forever on slower devices.
    } else if (companion.readyState >= 2) {
      stage.dataset.view = 'overlay';
    }
    if (!paused && companion.paused && !syncing) {
      syncing = true;
      companion.play().catch(error => {
        if (error.name !== 'AbortError') failedView();
      }).finally(() => { syncing = false; });
    }
  }
  function updateTime() {
    seek.value = master.currentTime;
    elapsed.textContent = clock(master.currentTime);
    seek.setAttribute('aria-valuetext', master.currentTime.toFixed(1) + ' of 15 seconds');
    syncPicture();
  }
  function start() {
    movie.pause();
    example.pause();
    message('');
    master.play().catch(error => {
      if (error.name !== 'AbortError') message('Playback unavailable. Download the full launch film below.');
    });
  }
  function toggle() {
    if (master.paused) start();
    else master.pause();
  }
  // Keep native video controls as the fallback until enhanced controls are ready.
  companion.muted = true;
  choices.forEach(button => button.addEventListener('click', () =>
    select(button.getAttribute('aria-controls') === 'overlay')));
  for (const event of ['loadedmetadata', 'canplay', 'seeked']) companion.addEventListener(event, syncPicture);
  companion.addEventListener('error', failedView);
  master.addEventListener('play', () => { movie.pause(); example.pause(); label(); syncPicture(); });
  master.addEventListener('playing', () => { stalled = false; syncPicture(); });
  master.addEventListener('waiting', () => { stalled = true; companion.pause(); });
  master.addEventListener('pause', () => { stalled = false; companion.pause(); updateTime(); label(); });
  master.addEventListener('volumechange', label);
  for (const event of ['timeupdate', 'seeking', 'seeked']) master.addEventListener(event, updateTime);
  master.addEventListener('error', () => message('Download the full launch film below to watch it locally.'));
  movie.addEventListener('play', () => master.pause());
  example.addEventListener('play', () => master.pause());
  document.addEventListener('visibilitychange', () => { if (document.hidden) master.pause(); });
  watch.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    stage.scrollIntoView({ block: 'center', behavior: 'instant' });
    listen.focus({ preventScroll: true });
    if (master.paused) start();
  });
  stage.querySelector('.pictures').addEventListener('click', toggle);
  listen.addEventListener('click', toggle);
  seek.addEventListener('input', () => {
    master.currentTime = Math.min(Number(seek.value), 15 - 1 / 30);
    elapsed.textContent = clock(master.currentTime);
    if (master.paused) label();
  });
  sound.addEventListener('click', () => { master.muted = !master.muted; });
  cc.addEventListener('click', () => { captions = !captions; setCaptions(); });
  if (document.fullscreenEnabled && stage.requestFullscreen) {
    theater.hidden = false;
    theater.addEventListener('click', async () => {
      try {
        if (document.fullscreenElement === stage) await document.exitFullscreen();
        else await stage.requestFullscreen();
      } catch { message('Full screen is unavailable in this browser.'); }
    });
    document.addEventListener('fullscreenchange', () => {
      const name = document.fullscreenElement === stage ? 'Exit full screen' : 'Full screen';
      theater.setAttribute('aria-label', name);
      theater.title = name;
    });
  }
  stage.querySelector('.controller').hidden = listen.hidden = group.hidden = false;
  master.controls = false;
  label();
  setCaptions();
}
setupCinema();
