// Admin bar for v7cms
// Loaded by the page's small loader only in a browser that holds the v7cms_admin
// marker cookie. It asks the app who is logged in, once, and shows a bar for admins.
// The cookie is only a hint: the answer from /api/auth/me is what counts.

(function() {
  'use strict';

  const MARKER = 'v7cms_admin';
  const BAR_HEIGHT = 36;

  start();

  async function start() {
    try {
      const response = await fetch('/api/auth/me', { credentials: 'include' });
      // A rate limit or server error says nothing about the login: keep the
      // marker so a later page view asks again.
      if (!response.ok) return;
      const data = await response.json();

      if (!data.logged_in) {
        // A stale marker: remove it so later page views stop asking.
        clearMarker();
        return;
      }

      // A logged-in user who is not an admin gets no bar (the marker is harmless).
      if (!data.user || !data.user.admin) return;

      insertBar(data.user);
      fillEmptyPostsCta();
    } catch (error) {
      console.error('Failed to check auth status:', error);
    }
  }

  function clearMarker() {
    document.cookie = `${MARKER}=; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT; SameSite=Lax`;
  }

  // The built page says which record it shows (see the body tag's data attributes).
  // The admin app has no link to a single record, so the edit link opens the admin.
  function editLink() {
    const type = document.body.getAttribute('data-v7cms-type');
    const id = document.body.getAttribute('data-v7cms-id');
    if (!id || (type !== 'post' && type !== 'page')) return null;
    return { text: type === 'post' ? 'Edit this post' : 'Edit this page', href: '/admin/' };
  }

  function insertBar(user) {
    const bar = document.createElement('div');
    bar.id = 'v7cms-admin-bar';
    bar.setAttribute('role', 'navigation');
    bar.setAttribute('aria-label', 'Site administration');
    bar.style.cssText = [
      'position:fixed', 'top:0', 'left:0', 'right:0', 'z-index:2147483000',
      `height:${BAR_HEIGHT}px`, 'box-sizing:border-box', 'padding:0 16px',
      'display:flex', 'align-items:center', 'gap:16px',
      'background:#1f2937', 'color:#f9fafb',
      'font:14px/1 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif'
    ].join(';');

    const label = document.createElement('strong');
    label.textContent = 'Admin';
    bar.appendChild(label);

    bar.appendChild(barLink('Dashboard', '/admin/'));

    const edit = editLink();
    if (edit) bar.appendChild(barLink(edit.text, edit.href));

    const name = document.createElement('span');
    name.textContent = user.name || user.email || '';
    name.style.cssText = 'margin-left:auto;opacity:0.8';
    bar.appendChild(name);

    document.body.insertBefore(bar, document.body.firstChild);

    // Keep the page's own top padding and add the bar's height to it.
    const padding = parseFloat(getComputedStyle(document.body).paddingTop) || 0;
    document.body.style.paddingTop = `${padding + BAR_HEIGHT}px`;
    moveStuckElements(bar);
  }

  // A fixed or sticky element at top:0 (a site header, a nav) would sit under the
  // bar, so move it down by the bar's height. Done once, after the bar is in place.
  function moveStuckElements(bar) {
    const candidates = new Set(document.querySelectorAll('header, nav'));
    Array.from(document.body.children).forEach(el => candidates.add(el));
    candidates.forEach(function(el) {
      if (el === bar) return;
      const style = getComputedStyle(el);
      if ((style.position === 'fixed' || style.position === 'sticky') && style.top === '0px') {
        el.style.top = `${BAR_HEIGHT}px`;
      }
    });
  }

  function barLink(text, href) {
    const a = document.createElement('a');
    a.href = href;
    a.textContent = text;
    a.style.cssText = 'color:#f9fafb !important;text-decoration:underline';
    return a;
  }

  // The home page of a site with no posts invites the admin to start writing.
  function fillEmptyPostsCta() {
    const cta = document.getElementById('empty-posts-cta');
    if (!cta) return;

    const text = document.createElement('p');
    text.className = 'text-gray-500 mb-6';
    text.textContent = 'Get started by creating your first post in the admin panel.';

    const link = document.createElement('a');
    link.href = '/admin/';
    link.className = 'inline-block bg-blue-600 hover:bg-blue-700 text-white font-semibold py-3 px-6 rounded-lg shadow transition';
    link.textContent = 'Go to Admin Panel';

    cta.replaceChildren(text, link);
  }
})();
