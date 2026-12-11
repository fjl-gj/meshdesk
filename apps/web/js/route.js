(() => {
  if (location.hostname !== 'app.meshdeskai.com') return;
  try {
    const params = new URLSearchParams(location.search);
    if (params.get('mode') === 'mobile') {
      sessionStorage.setItem('meshdesk_web_force_mobile', '1');
      return;
    }
    if (sessionStorage.getItem('meshdesk_web_force_mobile') === '1') return;
    if (params.has('pair') || /meshdesk-pair:\/\//i.test(location.href)) return;
  } catch (_) {}
  const ua = navigator.userAgent || '';
  const isMobileUA = /android|iphone|ipad|ipod|mobile|harmonyos|micromessenger/i.test(ua);
  const isIPadOS = navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1;
  const isNarrow = window.innerWidth <= 820;
  const isStandalone = !!(window.matchMedia && window.matchMedia('(display-mode: standalone)').matches) || window.navigator.standalone === true;
  if (!isMobileUA && !isIPadOS && !isNarrow && !isStandalone) {
    location.replace('https://account.meshdeskai.com/');
  }
})();
