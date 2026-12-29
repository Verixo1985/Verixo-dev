// @ts-nocheck
import React, { useMemo, useState } from 'react';

export function buildPage(text) {
  const blocks = [...String(text || '').matchAll(/```(\w*)[^\n]*\n([\s\S]*?)```/g)].map((m) => ({ lang: m[1].toLowerCase(), code: m[2] }));
  const page = blocks.find((b) => b.lang === 'html' || /<html|<body/i.test(b.code));
  if (page === undefined) return '';
  const css = blocks.filter((b) => b.lang === 'css').map((b) => b.code).join('\n');
  const js = blocks.filter((b) => b.lang === 'js' || b.lang === 'javascript').map((b) => b.code).join('\n');
  const keepOnline = (tag) => (tag.includes('//') ? tag : '');
  let html = page.code.replace(/<link[^>]*>/gi, keepOnline).replace(/<script[^>]*src=[^>]*>\s*<\/script>/gi, keepOnline);
  if (css) {
    const style = '<style>\n' + css + '</style>\n';
    html = /<\/head>/i.test(html) ? html.replace(/<\/head>/i, (t) => style + t) : style + html;
  }
  if (js) {
    const script = '<script>\n' + js + '</' + 'script>\n';
    html = /<\/body>/i.test(html) ? html.replace(/<\/body>/i, (t) => script + t) : html + script;
  }
  return html;
}

const btn = { padding: '12px 20px', background: '#2563eb', color: 'white', border: 'none', borderRadius: '10px', fontSize: '15px', fontWeight: 600, cursor: 'pointer' };

export default function VerixoPreview({ text }) {
  const page = useMemo(() => buildPage(text), [text]);
  const [note, setNote] = useState('');
  if (page === '') return null;
  const copy = async () => {
    try { await navigator.clipboard.writeText(page); setNote('Copied'); } catch (e) { setNote('Copy failed'); }
    setTimeout(() => setNote(''), 2000);
  };
  const download = () => {
    const url = URL.createObjectURL(new Blob([page], { type: 'text/html' }));
    const a = document.createElement('a');
    a.href = url; a.download = 'verixo-app.html';
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  return (
    <div style={{ marginTop: '24px' }}>
      <h3 style={{ color: '#1e293b', marginBottom: '12px' }}>Live Preview</h3>
      <iframe title="Live preview" srcDoc={page} sandbox="allow-scripts allow-forms allow-modals" style={{ width: '100%', height: '500px', border: '1px solid #e2e8f0', borderRadius: '12px', background: 'white', boxSizing: 'border-box' }} />
      <div style={{ display: 'flex', gap: '12px', flexWrap: 'wrap', alignItems: 'center', marginTop: '12px' }}>
        <button onClick={copy} style={btn}>Copy Code</button>
        <button onClick={download} style={btn}>Download App</button>
        <span style={{ color: '#64748b' }}>{note}</span>
      </div>
    </div>
  );
}
