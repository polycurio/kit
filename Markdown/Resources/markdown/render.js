// metis's replies in the web renderer: markdown-it with two small plugins of ours (maths → KaTeX, task boxes),
// Prism for code, and pictures served from the Mac through metis-file://. The same rules as the native reader
// (Kit/Markdown/Markdown.swift): a `$` opens maths only before a non-space non-digit, so money stays text.
(function () {
  var input = {};
  var esc = function (s) { return s.replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); };
  var alias = { ts: 'typescript', tsx: 'typescript', js: 'javascript', jsx: 'javascript', mjs: 'javascript', py: 'python', golang: 'go',
                sh: 'bash', zsh: 'bash', shell: 'bash', console: 'bash', jsonc: 'json', postgres: 'sql', postgresql: 'sql', sqlite: 'sql' };

  var md = window.markdownit({
    html: false, linkify: true, breaks: false,
    highlight: function (code, lang) {
      var name = (lang || '').toLowerCase();
      var grammar = Prism.languages[alias[name] || name];
      var body = grammar ? Prism.highlight(code, grammar, alias[name] || name) : esc(code);
      return '<pre class="code">' + (lang ? '<div class="lang">' + esc(lang) + '</div>' : '') +
        '<button class="copy" onclick="mdCopy(this)">Copy</button><code>' + body + '</code></pre>';
    }
  });

  function tex(s, display) {
    try { return katex.renderToString(s, { displayMode: display, throwOnError: false, output: 'html' }); }
    catch (e) { return '<code>' + esc(s) + '</code>'; }
  }

  // Inline maths: $…$, \(…\) and $$…$$ inside a line.
  md.inline.ruler.before('escape', 'md_math', function (state, silent) {
    var s = state.src, p = state.pos, max = state.posMax, open, close, start, end;
    if (s.charCodeAt(p) === 0x5C /* \ */ && s.charCodeAt(p + 1) === 0x28 /* ( */) {
      start = p + 2; end = s.indexOf('\\)', start);
      if (end < 0 || end > max) return false;
      close = end + 2;
    } else if (s.charCodeAt(p) === 0x24 /* $ */) {
      if (s.charCodeAt(p + 1) === 0x24) {
        start = p + 2; end = s.indexOf('$$', start);
        if (end <= start || end > max) return false;
        close = end + 2;
      } else {
        var next = s[p + 1];
        if (!next || /\s|\d/.test(next)) return false;
        start = p + 1; end = -1;
        for (var j = start; j < max; j++) {
          if (s[j] === '\\') { j++; continue; }
          if (s[j] === '$') { if (!/\s/.test(s[j - 1]) && !/\d/.test(s[j + 1] || '')) end = j; break; }
        }
        if (end < 0) return false;
        close = end + 1;
      }
    } else return false;
    if (!silent) { var t = state.push('md_math', '', 0); t.content = s.slice(start, end).trim(); }
    state.pos = close;
    return true;
  });
  md.renderer.rules.md_math = function (tokens, i) { return tex(tokens[i].content, false); };

  // Display maths: $$ … $$ or \[ … \] on their own lines; unclosed stays text.
  md.block.ruler.before('fence', 'md_math_block', function (state, startLine, endLine, silent) {
    var line = function (n) { return state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]).trim(); };
    var first = line(startLine), close;
    if (first.indexOf('$$') === 0) close = '$$'; else if (first.indexOf('\\[') === 0) close = '\\]'; else return false;
    var body = [], rest = first.slice(2), n = startLine;
    if (rest.length > close.length && rest.slice(-close.length) === close) { body.push(rest.slice(0, -close.length)); }
    else {
      if (rest) body.push(rest);
      for (n = startLine + 1; n < endLine; n++) {
        var l = line(n);
        if (l.slice(-close.length) === close) { body.push(l.slice(0, -close.length)); break; }
        body.push(l);
      }
      if (n >= endLine) return false;
    }
    if (silent) return true;
    var t = state.push('md_math_block', '', 0);
    t.content = body.join('\n').trim();
    t.map = [startLine, n + 1];
    state.line = n + 1;
    return true;
  }, { alt: ['paragraph', 'blockquote', 'list'] });
  md.renderer.rules.md_math_block = function (tokens, i) { return '<div class="math-display">' + tex(tokens[i].content, true) + '</div>'; };

  // Task boxes: "- [ ] x" and "- [x] y".
  md.core.ruler.after('inline', 'md_tasks', function (state) {
    var t = state.tokens;
    for (var i = 2; i < t.length; i++) {
      if (t[i].type !== 'inline' || t[i - 1].type !== 'paragraph_open' || t[i - 2].type !== 'list_item_open') continue;
      var m = /^\[([ xX])\]\s+/.exec(t[i].content);
      if (!m) continue;
      var first = t[i].children[0];
      if (first && first.type === 'text') first.content = first.content.replace(/^\[([ xX])\]\s+/, '');
      var box = new state.Token('html_inline', '', 0);
      box.content = '<span class="box' + (m[1] === ' ' ? '' : ' done') + '"></span>';
      t[i].children.unshift(box);
      t[i - 2].attrJoin('class', 'task');
    }
  });

  // markdown-it refuses file: addresses; pictures on the Mac are allowed (javascript:, vbscript: and data: stay out,
  // but for data: pictures).
  md.validateLink = function (url) {
    var u = url.trim().toLowerCase();
    return /^(vbscript|javascript|data):/.test(u) ? /^data:image\/(gif|png|jpeg|webp);/.test(u) : true;
  };
  var decode = function (s) { try { return decodeURI(s); } catch (e) { return s; } };

  // Pictures: from the Mac through metis-file://, from the web unless turned off; hidden ones fold to a chip. `src` is
  // decoded (markdown-it hands it %-encoded), so it is encoded once and matches the native renderer's hidden keys.
  function pictureURL(src, raw) {
    if (/^https?:\/\//.test(src)) return input.webPictures ? raw : null;
    var path = src;
    if (src.indexOf('file://') === 0) path = src.slice(7);
    else if (src.indexOf('~/') === 0) path = input.home + src.slice(1);
    else if (src[0] !== '/') { if (!input.base) return null; path = input.base + '/' + src; }
    return 'metis-file://' + encodeURI(path);
  }
  md.renderer.rules.image = function (tokens, i) {
    var t = tokens[i], raw = t.attrGet('src') || '', src = decode(raw), alt = t.content || '';
    var url = pictureURL(src, raw);
    if (!url) return '<a href="' + esc(raw) + '">' + esc(alt || src) + '</a>';
    if ((input.hidden || []).indexOf(src) >= 0)
      return '<span class="chip">Picture hidden<a data-src="' + esc(src) + '" onclick="mdShow(this)">Show</a></span>';
    return '<span class="pic"><a href="' + esc(url) + '"><img src="' + esc(url) + '" alt="' + esc(alt) + '" onload="mdHeight()" onerror="mdBroken(this)"></a>' +
      '<button class="hide" title="Hide this picture" data-src="' + esc(src) + '" onclick="mdHide(this)">⌀</button></span>';
  };

  var post = function (o) { try { window.webkit.messageHandlers.md.postMessage(o); } catch (e) {} };
  window.mdHeight = function () { post({ height: document.getElementById('c').getBoundingClientRect().height }); };
  window.mdCopy = function (b) {
    navigator.clipboard.writeText(b.parentNode.querySelector('code').innerText);
    b.textContent = 'Copied'; setTimeout(function () { b.textContent = 'Copy'; }, 1200);
  };
  window.mdHide = function (b) { var s = b.getAttribute('data-src'); post({ hide: s }); input.hidden = (input.hidden || []).concat([s]); draw(); };
  window.mdShow = function (a) { var s = a.getAttribute('data-src'); post({ show: s }); input.hidden = (input.hidden || []).filter(function (x) { return x !== s; }); draw(); };
  window.mdBroken = function (img) { var a = img.closest('.pic'); if (a) a.outerHTML = '<span>' + esc(img.alt || '') + '</span>'; mdHeight(); };

  function draw() {
    document.getElementById('vars').textContent = input.css || '';
    document.getElementById('c').innerHTML = md.render(input.text || '');
    mdHeight();
  }
  window.mdRender = function (o) { input = o; draw(); };
  new ResizeObserver(function () { mdHeight(); }).observe(document.body);
})();
