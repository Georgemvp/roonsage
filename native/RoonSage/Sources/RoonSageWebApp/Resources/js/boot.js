try {
  const s = localStorage.getItem('roonsage_theme') || 'donker';
  const dark = s === 'auto' ? matchMedia('(prefers-color-scheme: dark)').matches : !['licht', 'zilver'].includes(s);
  const t = s === 'auto' ? (dark ? 'donker' : 'licht') : s;
  const r = document.documentElement;
  r.setAttribute('data-thema', t);
  r.setAttribute('data-modus', dark ? 'donker' : 'licht');
  if (localStorage.getItem('roonsage_lite') === '1') r.classList.add('lite');
  const meta = document.querySelector('meta[name="color-scheme"]');
  if (meta) meta.content = s === 'auto' ? 'light dark' : (dark ? 'dark' : 'light');
} catch (_) {}
