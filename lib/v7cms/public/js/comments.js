// Comments functionality for v7cms
// Handles loading comments, submitting new comments, and conditional form display

let commentsOffset = 0;
const COMMENTS_LIMIT = 20;
let messageTimer = null;

// Initialize when DOM is ready. The comments are not fetched yet: that waits for
// the section to come near the viewport (see setupLazyLoad).
document.addEventListener('DOMContentLoaded', function() {
  setupCommentForm();
  setupLoadMore();
  setupLazyLoad();
});

// One shared loader for Google's reCAPTCHA script, used by comments.js and forms.js.
// The first caller adds the script tag; everyone after gets the same promise. It
// resolves once grecaptcha is ready to execute, and rejects if the script fails
// or does not become ready within RECAPTCHA_LOAD_TIMEOUT_MS.
const RECAPTCHA_LOAD_TIMEOUT_MS = 10000;

function loadRecaptcha(key, enterprise) {
  if (window.v7cmsRecaptchaLoad) return window.v7cmsRecaptchaLoad;
  let promise;
  promise = new Promise(function(resolve, reject) {
    const script = document.createElement('script');
    let settled = false;
    let timer = null;

    const succeed = function() {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve();
    };
    // Let a later try start over: forget this load and drop its script tag. A
    // late onload or ready after this finds settled already true and does nothing.
    const fail = function(message) {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (window.v7cmsRecaptchaLoad === promise) window.v7cmsRecaptchaLoad = null;
      script.remove();
      reject(new Error(message));
    };

    timer = setTimeout(function() { fail('reCAPTCHA load timed out'); }, RECAPTCHA_LOAD_TIMEOUT_MS);
    script.src = `https://www.google.com/recaptcha/${enterprise ? 'enterprise' : 'api'}.js?render=${encodeURIComponent(key)}`;
    script.async = true;
    script.onload = function() {
      const api = enterprise ? window.grecaptcha?.enterprise : window.grecaptcha;
      if (typeof api?.ready === 'function') api.ready(succeed); else fail('reCAPTCHA loaded without its API');
    };
    script.onerror = function() { fail('reCAPTCHA failed to load'); };
    document.head.appendChild(script);
  });
  window.v7cmsRecaptchaLoad = promise;
  return promise;
}

// Fetch the comments the first time the section is within 300px of the viewport,
// at once when the page was opened at a fragment inside it, or at once when the
// browser cannot tell us when it scrolls into view.
let commentsStarted = false;

function startComments() {
  if (commentsStarted) return;
  commentsStarted = true;
  loadComments(POST_ID);
}

function setupLazyLoad() {
  const section = document.getElementById('comments');
  if (!section || !('IntersectionObserver' in window)) {
    startComments();
    return;
  }

  let fragment = window.location.hash.slice(1);
  try { fragment = decodeURIComponent(fragment); } catch (e) { /* use it as written */ }
  const target = fragment ? document.getElementById(fragment) : null;
  if (target && section.contains(target)) {
    startComments();
    return;
  }

  const observer = new IntersectionObserver(function(entries) {
    if (entries.some(entry => entry.isIntersecting)) {
      observer.disconnect();
      startComments();
    }
  }, { rootMargin: '300px' });
  observer.observe(section);
}

// Load the first page of approved comments. The template decides when the page is
// built which of three states this block is in: comments open (heading, form and
// list), comments closed with approved comments (heading, a closed notice and the
// list, no form), or comments closed with none approved (no block, no script).
async function loadComments(postId) {
  try {
    // Load and display comments (always show existing approved comments)
    const commentsResponse = await fetch(`/api/posts/${postId}/comments?limit=${COMMENTS_LIMIT}&offset=${commentsOffset}`);
    const data = await commentsResponse.json();

    displayComments(data.comments);
    updateCommentCount(data.pagination.total);

    // Show/hide Load More button
    const loadMoreBtn = document.getElementById('load-more');
    if (data.pagination.total > commentsOffset + data.comments.length) {
      loadMoreBtn.style.display = 'block';
    } else {
      loadMoreBtn.style.display = 'none';
    }

  } catch (error) {
    console.error('Error loading comments:', error);
  }
}

// Display comments in the list
function displayComments(comments) {
  const commentsList = document.getElementById('comments-list');

  comments.forEach(comment => {
    const commentEl = createCommentElement(comment);
    commentsList.appendChild(commentEl);
  });
}

// Create HTML element for a single comment
function createCommentElement(comment) {
  const div = document.createElement('div');
  div.className = 'bg-white rounded-lg shadow-sm border border-gray-200 p-6';

  const date = new Date(comment.created_at);
  const dateStr = date.toLocaleDateString('en-US', {
    year: 'numeric',
    month: 'long',
    day: 'numeric'
  });

  // Build author section (name + optional URL)
  let authorHTML = `<strong class="text-gray-900">${escapeHtml(comment.author_name)}</strong>`;
  if (/^https?:\/\//i.test(String(comment.author_url || '').trim())) {
    authorHTML = `<a href="${escapeHtml(String(comment.author_url).trim())}" target="_blank" rel="nofollow noopener" class="text-blue-600 hover:text-blue-800 font-semibold">${escapeHtml(comment.author_name)}</a>`;
  }

  div.innerHTML = `
    <div class="flex items-start justify-between mb-3">
      <div>
        ${authorHTML}
        <div class="text-sm text-gray-500">${dateStr}</div>
      </div>
    </div>
    <div class="text-gray-700 prose prose-sm max-w-none">
      ${escapeHtml(comment.content).replace(/\n/g, '<br>')}
    </div>
  `;

  return div;
}

// Update comment count display
function updateCommentCount(total) {
  const countEl = document.getElementById('comment-count');
  if (countEl) {
    countEl.textContent = total;
  }
}

const RECAPTCHA_LOADING_MESSAGE = 'Spam protection is still loading. Please try again in a moment.';

// Setup comment form submission
function setupCommentForm() {
  const form = document.getElementById('comment-form');
  // A page built while comments are closed has no form.
  if (!form) return;

  // Load the spam-protection script on the first sign the form is being used,
  // so Google's script is not part of an ordinary page view.
  if (RECAPTCHA_SITE_KEY) {
    const warm = function() {
      ['focusin', 'pointerdown', 'touchstart'].forEach(name => form.removeEventListener(name, warm));
      loadRecaptcha(RECAPTCHA_SITE_KEY, RECAPTCHA_ENTERPRISE).catch(function(error) {
        console.error('reCAPTCHA error:', error);
      });
    };
    ['focusin', 'pointerdown', 'touchstart'].forEach(name => form.addEventListener(name, warm));
  }

  form.addEventListener('submit', async function(e) {
    e.preventDefault();

    const submitBtn = document.getElementById('submit-btn');
    const messageEl = document.getElementById('form-message');

    // Disable submit button
    submitBtn.disabled = true;
    submitBtn.textContent = 'Submitting...';

    try {
      // Get a reCAPTCHA token (Enterprise or Standard v3). With no site key the
      // server skips verification, so submit without one. With a site key the
      // server rejects a missing token, so do not send anything until the API
      // can execute; the form stays filled in and can be submitted again.
      let token = null;
      if (RECAPTCHA_SITE_KEY) {
        try {
          await loadRecaptcha(RECAPTCHA_SITE_KEY, RECAPTCHA_ENTERPRISE);
        } catch (loadError) {
          console.error('reCAPTCHA error:', loadError);
          showMessage('error', RECAPTCHA_LOADING_MESSAGE);
          return;
        }
        const recaptchaObj = typeof grecaptcha === 'undefined' ? null : (RECAPTCHA_ENTERPRISE ? grecaptcha.enterprise : grecaptcha);
        if (typeof recaptchaObj?.execute !== 'function') {
          showMessage('error', RECAPTCHA_LOADING_MESSAGE);
          return;
        }
        try {
          token = await recaptchaObj.execute(RECAPTCHA_SITE_KEY, { action: 'submit_comment' });
        } catch (recaptchaError) {
          console.error('reCAPTCHA error:', recaptchaError);
          showMessage('error', RECAPTCHA_LOADING_MESSAGE);
          return;
        }
      }

      // Prepare form data
      const formData = {
        author_name: document.getElementById('author_name').value,
        author_email: document.getElementById('author_email').value,
        author_url: document.getElementById('author_url').value,
        content: document.getElementById('content').value,
        recaptcha_token: token
      };

      // Submit comment
      const response = await fetch(`/api/posts/${POST_ID}/comments`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify(formData)
      });

      const result = await response.json();

      if (response.ok) {
        // Success
        showMessage('success', 'Thank you! Your comment has been submitted and is awaiting moderation.');
        form.reset();
        // The list may not have loaded yet; start it so the count and comments show.
        startComments();
      } else if (response.status === 403) {
        // The built page can be stale: comments were closed after it was written
        closeCommentForm(form);
      } else {
        // Error
        showMessage('error', result.error || 'Failed to submit comment. Please try again.');
      }

    } catch (error) {
      console.error('Error submitting comment:', error);
      showMessage('error', 'An error occurred. Please try again.');
    } finally {
      // Re-enable submit button
      submitBtn.disabled = false;
      submitBtn.textContent = 'Submit Comment';
    }
  });
}

// Setup Load More button
function setupLoadMore() {
  const loadMoreBtn = document.getElementById('load-more');

  loadMoreBtn.addEventListener('click', async function() {
    loadMoreBtn.disabled = true;
    loadMoreBtn.textContent = 'Loading...';

    const nextOffset = commentsOffset + COMMENTS_LIMIT;

    try {
      const response = await fetch(`/api/posts/${POST_ID}/comments?limit=${COMMENTS_LIMIT}&offset=${nextOffset}`);
      const data = await response.json();

      displayComments(data.comments);
      commentsOffset = nextOffset;

      // Hide button if no more comments
      if (data.pagination.total <= commentsOffset + data.comments.length) {
        loadMoreBtn.style.display = 'none';
      }

    } catch (error) {
      console.error('Error loading more comments:', error);
    } finally {
      loadMoreBtn.disabled = false;
      loadMoreBtn.textContent = 'Load More Comments';
    }
  });
}

// Replace the form with the same notice the template writes when it builds a
// page with comments closed. The comments list stays.
function closeCommentForm(form) {
  if (document.getElementById('comments-closed-message')) return;
  const notice = document.createElement('div');
  notice.id = 'comments-closed-message';
  notice.className = 'p-3 rounded-lg text-sm bg-red-100 text-red-800 border border-red-200 mb-8';
  notice.textContent = 'Comments are closed for this post.';
  form.parentElement.replaceWith(notice);
}

// Show form message
function showMessage(type, message, persist) {
  const messageEl = document.getElementById('form-message');
  if (!messageEl) return;
  // An earlier message's timer must not hide this one.
  clearTimeout(messageTimer);
  messageEl.className = `p-3 rounded-lg text-sm ${type === 'success' ? 'bg-green-100 text-green-800 border border-green-200' : 'bg-red-100 text-red-800 border border-red-200'}`;
  messageEl.textContent = message;
  messageEl.classList.remove('hidden');

  if (persist) return;

  // Auto-hide after 5 seconds
  messageTimer = setTimeout(() => {
    messageEl.classList.add('hidden');
  }, 5000);
}

// Escape HTML to prevent XSS
function escapeHtml(text) {
  return String(text ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}
