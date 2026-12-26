"""Shared launcher for the offline Playwright checks."""
import os


def launch_browser(playwright):
    chrome = os.environ.get('MESHDESK_TEST_CHROME')
    if chrome:
        return playwright.chromium.launch(executable_path=chrome)
    if os.environ.get('MESHDESK_TEST_BROWSER') == 'chromium':
        return playwright.chromium.launch()
    if os.name == 'nt':
        # WebKit r2227 on Windows can stop dispatching even JS timers for
        # ~5s with JIT enabled. Keep the normal action timeouts and
        # real pointer/keyboard checks. Scope this to the test browser only.
        env = os.environ.copy()
        env.setdefault('JSC_useJIT', 'false')
        return playwright.webkit.launch(env=env)
    return playwright.webkit.launch()
