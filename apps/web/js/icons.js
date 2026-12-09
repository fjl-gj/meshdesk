export const PROVIDER_META = {
  antigravity: { color: '#3B82F6', label: 'Antigravity', tag: 'AGY' },
  codex: { color: '#10B981', label: 'Codex', tag: 'Codex' },
  claude: { color: '#D97706', label: 'Claude', tag: 'Claude' },
  dsh: { color: '#06B6D4', label: 'DeepSeek', tag: 'DeepSeek' },
  workbuddy: { color: '#7C3AED', label: 'WorkBuddy', tag: 'WorkBuddy' },
  opencode: { color: '#6366F1', label: 'OpenCode', tag: 'OpenCode' },
  gemini: { color: '#8B5CF6', label: 'Gemini', tag: 'Gemini' },
};

export function providerColor(id) {
  return PROVIDER_META[id]?.color || '#71717A';
}

export function providerLabel(id) {
  return PROVIDER_META[id]?.label || id || 'Agent';
}

export function providerTag(id) {
  return PROVIDER_META[id]?.tag || id || 'Agent';
}

function hexAlpha(hex, a) {
  const h = hex.replace('#', '');
  const n = parseInt(h, 16);
  return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${a})`;
}

function glyphSvg(id, size, color) {
  const s = Math.round(size * 10) / 10;
  let inner = '';
  if (!id) {
    inner = '<rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/>';
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="2">${inner}</svg>`;
  }
  if (id === 'antigravity') {
    inner = `<path fill="${color}" d="M12 2 Q13.5 10.5 22 12 Q13.5 13.5 12 22 Q10.5 13.5 2 12 Q10.5 10.5 12 2 Z"/>`;
  } else if (id === 'codex') {
    const pts = [0, 1, 2, 3, 4, 5].map((i) => {
      const a = (i * Math.PI) / 3 - Math.PI / 6;
      const cx = (12 + 3.8 * Math.cos(a)).toFixed(2);
      const cy = (12 + 3.8 * Math.sin(a)).toFixed(2);
      return `<circle cx="${cx}" cy="${cy}" r="4.2"/>`;
    }).join('');
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="1.8">${pts}</svg>`;
  } else if (id === 'dsh') {
    inner = `<path fill="${color}" d="M3.5 13 Q4.5 5 13 5.5 Q18 6 18 11 Q19.5 8 21.5 7.5 Q21 12 18.5 13.5 Q16 19 9.5 18.5 Q4 18 3.5 13 Z"/><circle cx="8.6" cy="11.2" r="1.3" fill="#fff"/>`;
  } else if (id === 'workbuddy') {
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none"><path stroke="${color}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" d="M4 7 L7.8 18 L12 10.5 L16.2 18 L20 7"/><circle cx="12" cy="5.5" r="1.6" fill="${color}"/></svg>`;
  } else if (id === 'claude') {
    const rays = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9].map((i) => {
      const a = (i * Math.PI * 2) / 10;
      const x1 = (12 + 2.2 * Math.cos(a)).toFixed(2);
      const y1 = (12 + 2.2 * Math.sin(a)).toFixed(2);
      const x2 = (12 + 8.8 * Math.cos(a)).toFixed(2);
      const y2 = (12 + 8.8 * Math.sin(a)).toFixed(2);
      return `<line x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}"/>`;
    }).join('');
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" stroke="${color}" stroke-width="2" stroke-linecap="round">${rays}</svg>`;
  } else if (id === 'opencode') {
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="16" height="16" rx="4"/><polyline points="10 9 7.5 12 10 15"/><polyline points="14 9 16.5 12 14 15"/></svg>`;
  } else {
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="2"><path d="M12 3l2.5 6.5L21 12l-6.5 2.5L12 21l-2.5-6.5L3 12l6.5-2.5z"/></svg>`;
  }
  return `<svg width="${s}" height="${s}" viewBox="0 0 24 24">${inner}</svg>`;
}

export function agentLogoHtml(providerId, size = 28) {
  const color = providerColor(providerId);
  const bg = hexAlpha(color, 0.13);
  const bd = hexAlpha(color, 0.18);
  const radius = Math.round(size * 0.29);
  const glyph = glyphSvg(providerId, size * 0.56, color);
  return `<span class="agent-badge" style="width:${size}px;height:${size}px;border-radius:${radius}px;background:${bg};border:1px solid ${bd}">${glyph}</span>`;
}
