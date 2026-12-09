// Lightweight, XSS-safe Markdown renderer with fenced code blocks & copy buttons.
export function escHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  }[c]));
}

function safeHttpUrl(escapedRaw) {
  const unescaped = String(escapedRaw || '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'");
  if (/[\s"'<>\\\x00-\x1f]/.test(unescaped)) return '';
  try {
    const u = new URL(unescaped);
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return '';
    return escHtml(u.href);
  } catch {
    return '';
  }
}

function renderInline(line) {
  let out = escHtml(line);
  out = out.replace(/`([^`]+)`/g, '<code class="inline-code">$1</code>');
  out = out.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  out = out.replace(/\*([^*]+)\*/g, '<em>$1</em>');
  out = out.replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g, (full, label, rawUrl) => {
    const clean = safeHttpUrl(rawUrl);
    return clean ? `<a href="${clean}" target="_blank" rel="noopener noreferrer">${label}</a>` : full;
  });
  return out;
}

export function renderMarkdown(raw) {
  const src = String(raw || '').replace(/\r\n/g, '\n');
  const blocks = [];
  const fenceRe = /```([a-zA-Z0-9_+-]*)\n([\s\S]*?)```/g;
  let last = 0;
  let m;
  while ((m = fenceRe.exec(src)) !== null) {
    if (m.index > last) blocks.push({ type: 'text', body: src.slice(last, m.index) });
    blocks.push({ type: 'code', lang: m[1] || 'text', body: m[2] });
    last = fenceRe.lastIndex;
  }
  if (last < src.length) blocks.push({ type: 'text', body: src.slice(last) });

  return blocks.map((b) => {
    if (b.type === 'code') {
      const encoded = encodeURIComponent(b.body);
      return `<div class="code-block"><div class="code-hd"><span>${escHtml(b.lang)}</span><button type="button" class="copy-code-btn" data-copy-code="${encoded}">复制</button></div><pre><code>${escHtml(b.body)}</code></pre></div>`;
    }
    const lines = b.body.split('\n');
    const html = [];
    let inList = false;
    for (const line of lines) {
      const trimmed = line.trim();
      if (!trimmed) {
        if (inList) { html.push('</ul>'); inList = false; }
        continue;
      }
      const hm = trimmed.match(/^(#{1,3})\s+(.+)$/);
      if (hm) {
        if (inList) { html.push('</ul>'); inList = false; }
        const lvl = Math.min(4, hm[1].length + 1);
        html.push(`<h${lvl}>${renderInline(hm[2])}</h${lvl}>`);
        continue;
      }
      const lm = trimmed.match(/^[-*]\s+(.+)$/);
      if (lm) {
        if (!inList) { html.push('<ul>'); inList = true; }
        html.push(`<li>${renderInline(lm[1])}</li>`);
        continue;
      }
      if (inList) { html.push('</ul>'); inList = false; }
      html.push(`<p>${renderInline(line)}</p>`);
    }
    if (inList) html.push('</ul>');
    return html.join('');
  }).join('');
}
