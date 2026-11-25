// The theme before the first paint (src/theme/theme.ts takes over once the
// app loads): the saved choice, else the device's appearance. A file rather
// than an inline script, so the Content-Security-Policy can forbid inline
// scripts.
(function () {
  var theme;
  try {
    theme = localStorage.getItem('dineqr.admin.theme');
  } catch (e) {}
  if (theme !== 'light' && theme !== 'dark') {
    theme = window.matchMedia && matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark';
  }
  document.documentElement.setAttribute('data-theme', theme);
  var bar = document.querySelector('meta[name="theme-color"]');
  if (bar) bar.setAttribute('content', theme === 'light' ? '#f6f2f1' : '#140a0c');
})();