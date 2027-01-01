try {
  const BAR_COLORS = { donker: '#13121a', koper: '#141110', amber: '#1c1512', aurora: '#0d151c', oled: '#000000', licht: '#f5f1fc', zilver: '#eceef3' };
  const s = localStorage.getItem('roonsage_theme') || 'donker';
  const dark = s === 'auto' ? matchMedia('(prefers-color-scheme: dark)').matches : !['licht', 'zilver'].includes(s);
  const t = s === 'auto' ? (dark ? 'donker' : 'licht') : s;
  const r = document.documentElement;
  r.setAttribute('data-thema', t);
  r.setAttribute('data-modus', dark ? 'donker' : 'licht');
  if (localStorage.getItem('roonsage_lite') === '1') r.classList.add('lite');
  const meta = document.querySelector('meta[name="color-scheme"]');
  if (meta) meta.content = s === 'auto' ? 'light dark' : (dark ? 'dark' : 'light');
  const tc = document.querySelector('meta[name="theme-color"]');
  if (tc && BAR_COLORS[t]) tc.content = BAR_COLORS[t];
} catch (_) {}
