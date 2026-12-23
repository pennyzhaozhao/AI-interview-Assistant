(() => {
  const speakerIcon = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="32" height="32" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M2 9.723C2 9.508 2 8.613 2.556 8.056C3.113 7.5 4.008 7.5 4.223 7.5L4.223 7.5C4.25 7.5 4.377 7.5 4.484 7.458C4.59 7.416 4.683 7.329 4.702 7.311L5.063 6.974C6.688 5.458 7.436 4.76 8.218 5.099C9 5.439 9 6.462 9 8.685L9 15.315C9 17.538 9 18.561 8.218 18.901C7.436 19.24 6.688 18.542 5.063 17.026L4.702 16.689C4.683 16.671 4.59 16.584 4.484 16.542C4.377 16.5 4.25 16.5 4.223 16.5L4.223 16.5C4.008 16.5 3.113 16.5 2.556 15.944C2 15.387 2 14.492 2 14.277Z"/><path d="M12.621 9.879A3 3 0 0 1 12.621 14.121"/><path d="M15.627 6.873A7.25 7.25 0 0 1 15.627 17.127"/><path d="M18.632 3.868A11.5 11.5 0 0 1 18.632 20.132"/></svg>';
const pauseIcon = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="32" height="32" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M4 5.5C4 4.85 4 4.025 4.513 3.513C5.025 3 5.85 3 6.5 3L6.5 3C7.15 3 7.975 3 8.487 3.513C9 4.025 9 4.85 9 5.5L9 18.5C9 19.15 9 19.975 8.487 20.487C7.975 21 7.15 21 6.5 21L6.5 21C5.85 21 5.025 21 4.513 20.487C4 19.975 4 19.15 4 18.5Z"/><path d="M15 5.5C15 4.85 15 4.025 15.513 3.513C16.025 3 16.85 3 17.5 3L17.5 3C18.15 3 18.975 3 19.487 3.513C20 4.025 20 4.85 20 5.5L20 18.5C20 19.15 20 19.975 19.487 20.487C18.975 21 18.15 21 17.5 21L17.5 21C16.85 21 16.025 21 15.513 20.487C15 19.975 15 19.15 15 18.5Z"/></svg>';
  const playIcon = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="32" height="32" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M5 9.331C5 5.686 5 3.795 6.405 3.007C7.811 2.219 9.424 3.206 12.533 5.108L16.897 7.777C19.746 9.52 21.28 10.458 21.28 12C21.28 13.542 19.746 14.48 16.897 16.223L12.533 18.892C9.424 20.794 7.811 21.781 6.405 20.993C5 20.205 5 18.314 5 14.669Z"/></svg>';
  const excluded = 'pre, code, math, .katex, .code-card, .math-display, .formula-source';
  const blockBoundary = 'br, p, li, h1, h2, h3, h4, blockquote';
  const word = /[\p{L}\p{N}]+(?:[’'-][\p{L}\p{N}]+)*/gu;

  function collectPassages(answer) {
    const passages = [];
    const segmenter = typeof Intl.Segmenter === 'function'
      ? new Intl.Segmenter('en', {granularity: 'sentence'}) : null;
    let text = '', nodes = [];
    function flush() {
      const parts = segmenter ? segmenter.segment(text)
        : [...text.matchAll(/[^.!?]+(?:[.!?]+|$)/g)].map(m => ({segment: m[0], index: m.index}));
      for (const {segment, index} of parts) {
        const leading = segment.match(/^\s*(?:[•–-]\s*)?/)[0].length;
        const spoken = segment.slice(leading).trimEnd();
        if (!/[a-z]/i.test(spoken) || /[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/.test(spoken)) continue;
        const start = index + leading, end = start + spoken.length;
        const spans = nodes.filter(node => node.end > start && node.start < end).map(entry => ({
          node: entry.node,
          start: Math.max(start, entry.start) - start,
          end: Math.min(end, entry.end) - start,
          offset: Math.max(0, start - entry.start)
        }));
        if (spans.length) passages.push({spoken, spans, words:[...spoken.matchAll(word)]});
      }
      text = '';
      nodes = [];
    }
    function visit(node) {
      if (node.nodeType === Node.TEXT_NODE) {
        const start = text.length;
        text += node.data;
        nodes.push({node, start, end: text.length});
      } else if (node.nodeType === Node.ELEMENT_NODE) {
        if (node.matches(excluded)) { text += ' '; return; }
        const boundary = node.matches(blockBoundary);
        if (boundary) flush();
        for (const child of node.childNodes) visit(child);
        if (boundary) flush();
      }
    }
    for (const block of answer.children) { visit(block); flush(); }
    return passages;
  }

  function rangesFor(passage, start, end) {
    return passage.spans.flatMap(span => {
      const lo = Math.max(start, span.start), hi = Math.min(end, span.end);
      if (lo >= hi) return [];
      const range = document.createRange();
      range.setStart(span.node, span.offset + lo - span.start);
      range.setEnd(span.node, span.offset + hi - span.start);
      return [range];
    });
  }

  window.createAnswerReadAloud = (answer, zh) => {
    const synth = window.speechSynthesis;
    if (!synth || typeof window.SpeechSynthesisUtterance !== 'function') return {update() {}, stop() {}};

    const controls = document.createElement('div');
    controls.className = 'read-aloud-controls';
    controls.hidden = true;
    const focus = document.createElement('div');
    focus.className = 'read-aloud-focus';
    focus.hidden = true;
    const note = document.createElement('small');
    note.textContent = zh ? '朗读前请戴上耳机' : 'Wear headphones before playing.';
    const status = document.createElement('small');
    status.setAttribute('role', 'status');
    function button(label, action) {
      const el = document.createElement('button');
      el.type = 'button';
      el.setAttribute('aria-label', label);
      el.onclick = action;
      controls.append(el);
      return el;
    }
    const speaker = button(zh ? '从头朗读' : 'Read from the beginning', () => startAt(0, 0));
    speaker.innerHTML = speakerIcon;
    const speed = button('', changeSpeed);
    const transport = button('', togglePlayback);
    controls.append(note, status);
    answer.before(controls, focus);

    let passages = [], index = 0, offset = 0, readThrough = 0;
    let utterance = null, started = false, paused = false, finished = false, slow = true;

    function paint(follow = false) {
      const current = started && passages[index];
      const highlights = window.CSS?.highlights;
      focus.hidden = !current || !!(highlights && window.Highlight);
      if (current && !focus.hidden) {
        const colored = document.createElement('mark');
        colored.textContent = current.spoken.slice(0, readThrough);
        focus.replaceChildren(colored, document.createTextNode(current.spoken.slice(readThrough)));
      }
      if (highlights && window.Highlight) {
        const ranges = [];
        if (current) {
          for (let i = 0; i <= index; i++) {
            ranges.push(...rangesFor(passages[i], 0,
              i === index ? readThrough : passages[i].spoken.length));
          }
        }
        highlights.set('spoken-answer-sentence', new Highlight(...ranges));
      }
      if (!follow || !current) return;
      const anchor = rangesFor(current, offset, Math.min(current.spoken.length, Math.max(offset + 1, readThrough)))[0];
      const rect = anchor?.getBoundingClientRect();
      if (!rect) return;
      const top = controls.getBoundingClientRect().bottom + 12;
      const bottom = (window.visualViewport?.height || window.innerHeight) - 64;
      if (rect.top < top || rect.bottom > bottom) {
        window.scrollBy({top: rect.top - top - 12, behavior: 'instant'});
      }
    }

    function refresh() {
      controls.hidden = passages.length === 0;
      speed.textContent = slow ? (zh ? '慢速' : 'Slow speed') : (zh ? '正常语速' : 'Normal speed');
      speed.setAttribute('aria-label', speed.textContent);
      const playing = utterance !== null && !paused;
      transport.innerHTML = playing ? pauseIcon : playIcon;
      transport.setAttribute('aria-label', playing ? (zh ? '暂停朗读' : 'Pause reading')
        : (zh ? '开始或继续朗读' : 'Start or resume reading'));
    }

    function cancelUtterance() {
      if (!utterance) return;
      utterance = null;
      synth.cancel();
    }
    function stop() {
      cancelUtterance();
      paused = false;
      refresh();
    }
    function startAt(passage, charIndex) {
      if (!passages[passage]) return;
      cancelUtterance();
      index = passage;
      offset = readThrough = charIndex;
      started = true;
      paused = finished = false;
      status.textContent = '';
      paint(true);
      speak();
    }
    function speak() {
      const passage = passages[index];
      if (!passage) return;
      const start = offset;
      const item = new SpeechSynthesisUtterance(passage.spoken.slice(start));
      const english = synth.getVoices().filter(voice => voice.lang.toLowerCase().startsWith('en'));
      const voice = english.find(voice => voice.localService && voice.lang === 'en-US')
        || english.find(voice => voice.localService) || english[0];
      if (voice) item.voice = voice;
      item.lang = voice?.lang || 'en-US';
      item.rate = slow ? 0.78 : 1;
      item.onboundary = event => {
        if (utterance !== item || paused || event.name === 'sentence') return;
        const point = start + event.charIndex;
        const match = passage.words.find(entry => entry.index <= point && entry.index + entry[0].length > point)
          || passage.words.find(entry => entry.index >= point);
        if (!match) return;
        offset = match.index;
        readThrough = offset + match[0].length;
        paint(true);
      };
      item.onend = () => {
        if (utterance !== item) return;
        utterance = null;
        readThrough = passage.spoken.length;
        paint();
        if (index + 1 < passages.length) {
          index++;
          offset = readThrough = 0;
          paint(true);
          if (!paused) speak();
        } else {
          finished = true;
          refresh();
        }
      };
      item.onerror = () => {
        if (utterance !== item) return;
        stop();
        status.textContent = zh ? '无法朗读，请检查设备的英语语音设置。' : 'Could not read aloud. Check your English voice settings.';
      };
      utterance = item;
      refresh();
      if (synth.paused) synth.resume();
      synth.speak(item);
    }
    function togglePlayback() {
      if (!started || finished) { startAt(0, 0); return; }
      if (utterance && !paused) {
        paused = true;
        synth.pause();
      } else {
        paused = false;
        if (utterance) synth.resume(); else speak();
      }
      refresh();
    }
    function changeSpeed() {
      slow = !slow;
      if (utterance) {
        cancelUtterance();
        if (!paused) speak();
      }
      refresh();
    }
    function seekAtPoint(x, y) {
      const position = document.caretPositionFromPoint?.(x, y);
      const range = position ? null : document.caretRangeFromPoint?.(x, y);
      const node = position?.offsetNode || range?.startContainer;
      const caret = position?.offset ?? range?.startOffset;
      for (let i = 0; i < passages.length; i++) {
        for (const span of passages[i].spans) {
          if (span.node !== node || caret < span.offset || caret > span.offset + span.end - span.start) continue;
          const at = caret - span.offset + span.start;
          const match = passages[i].words.find(entry => entry.index + entry[0].length > at);
          if (match) {
            window.getSelection()?.removeAllRanges();
            startAt(i, match.index);
            return true;
          }
        }
      }
      return false;
    }
    let lastTap = null;
    answer.addEventListener('dblclick', event => {
      if (lastTap?.handled && performance.now() - lastTap.time < 450) {
        event.preventDefault();
        return;
      }
      if (seekAtPoint(event.clientX, event.clientY)) event.preventDefault();
    });
    answer.addEventListener('pointerup', event => {
      if (event.pointerType !== 'touch') return;
      const previous = lastTap;
      lastTap = {time: performance.now(), x: event.clientX, y: event.clientY, handled: false};
      if (previous && lastTap.time - previous.time < 350 &&
          Math.hypot(lastTap.x - previous.x, lastTap.y - previous.y) < 25) {
        lastTap.handled = seekAtPoint(lastTap.x, lastTap.y);
        if (lastTap.handled) event.preventDefault();
      }
    });
    function update(canRead) {
      const old = passages;
      passages = canRead ? collectPassages(answer) : [];
      if (started && (!passages[index] || old.slice(0, index + 1)
          .some((passage, i) => passage.spoken !== passages[i]?.spoken))) {
        stop();
        started = finished = false;
        index = offset = readThrough = 0;
        status.textContent = '';
      }
      refresh();
      paint();
    }

    window.addEventListener('pagehide', stop);
    return {update, stop};
  };
})();
