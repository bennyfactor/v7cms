/**
 * forms.js - Client-side form validation and AJAX submission for v7cms Form Builder
 */
(function() {
  'use strict';

  document.addEventListener('DOMContentLoaded', function() {
    document.querySelectorAll('form[data-form-slug]').forEach(initForm);
  });

  // Shared with comments.js: the first caller adds Google's script tag, everyone
  // after gets the same promise. Resolves once grecaptcha can execute; rejects on a
  // load failure or after RECAPTCHA_LOAD_TIMEOUT_MS.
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

  function initForm(formEl) {
    const slug = formEl.getAttribute('data-form-slug');
    const useRecaptcha = formEl.getAttribute('data-recaptcha') === 'true';
    const messageEl = formEl.querySelector('.form-message');

    // Load the spam-protection script on the first sign the form is being used.
    if (useRecaptcha && window.RECAPTCHA_SITE_KEY) {
      const events = ['focusin', 'pointerdown', 'touchstart'];
      const warm = function() {
        events.forEach(name => formEl.removeEventListener(name, warm));
        loadRecaptcha(window.RECAPTCHA_SITE_KEY, window.RECAPTCHA_ENTERPRISE).catch(function(err) {
          console.error('reCAPTCHA error:', err);
        });
      };
      events.forEach(name => formEl.addEventListener(name, warm));
    }

    formEl.addEventListener('submit', async function(e) {
      e.preventDefault();

      // Clear previous errors
      formEl.querySelectorAll('.field-error').forEach(el => el.remove());
      if (messageEl) {
        messageEl.classList.add('hidden');
        messageEl.textContent = '';
      }

      // Collect form data
      const data = {};
      formEl.querySelectorAll('input, textarea, select').forEach(function(input) {
        if (input.type === 'submit') return;
        if (input.type === 'checkbox') {
          data[input.name] = input.checked ? 'true' : 'false';
        } else if (input.type === 'radio') {
          if (input.checked) data[input.name] = input.value;
        } else {
          data[input.name] = input.value;
        }
      });

      // Client-side validation
      const errors = validateForm(formEl, data);
      if (errors.length > 0) {
        showErrors(formEl, errors);
        return;
      }

      // Get a reCAPTCHA token when the form needs one and the page has a site key.
      // The server rejects a missing token in that case, so if the API cannot
      // execute yet, send nothing and leave the form filled in for another try.
      // Disable the button before waiting for reCAPTCHA: the first submit may also
      // wait for the script to download, and a second click must not post twice.
      const submitBtn = formEl.querySelector('button[type="submit"]');
      const originalText = submitBtn.textContent;
      submitBtn.disabled = true;
      submitBtn.textContent = 'Submitting...';

      try {
        if (useRecaptcha && window.RECAPTCHA_SITE_KEY) {
          try {
            await loadRecaptcha(window.RECAPTCHA_SITE_KEY, window.RECAPTCHA_ENTERPRISE);
          } catch (err) {
            console.error('reCAPTCHA error:', err);
            showRecaptchaLoading(messageEl);
            return;
          }
          const recaptchaObj = typeof grecaptcha === 'undefined' ? null : (window.RECAPTCHA_ENTERPRISE ? grecaptcha.enterprise : grecaptcha);
          if (typeof recaptchaObj?.execute !== 'function') {
            showRecaptchaLoading(messageEl);
            return;
          }
          try {
            data.recaptcha_token = await recaptchaObj.execute(window.RECAPTCHA_SITE_KEY, { action: 'form_submit' });
          } catch (err) {
            console.error('reCAPTCHA error:', err);
            showRecaptchaLoading(messageEl);
            return;
          }
        }

        // Submit
        try {
          const response = await fetch(`/forms/${slug}/submit`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(data)
          });

          const result = await response.json();

          if (response.ok && result.success) {
            if (messageEl) {
              messageEl.textContent = result.message;
              messageEl.className = 'form-message mt-4 p-4 bg-green-50 text-green-700 rounded-lg';
            }
            formEl.reset();
          } else {
            const errs = result.errors || ['An error occurred. Please try again.'];
            showErrors(formEl, errs.map(e => ({ message: e })));
          }
        } catch (err) {
          console.error('Form submission error:', err);
          if (messageEl) {
            messageEl.textContent = 'An error occurred. Please try again.';
            messageEl.className = 'form-message mt-4 p-4 bg-red-50 text-red-700 rounded-lg';
          }
        }
      } finally {
        submitBtn.disabled = false;
        submitBtn.textContent = originalText;
      }
    });
  }

  function showRecaptchaLoading(messageEl) {
    if (!messageEl) return;
    messageEl.textContent = 'Spam protection is still loading. Please try again in a moment.';
    messageEl.className = 'form-message mt-4 p-4 bg-red-50 text-red-700 rounded-lg';
  }

  function validateForm(formEl, data) {
    const errors = [];
    const checkedRadioNames = new Set();
    formEl.querySelectorAll('input[required], textarea[required], select[required]').forEach(function(input) {
      if (input.type === 'radio') {
        const name = input.name;
        if (checkedRadioNames.has(name)) return;
        checkedRadioNames.add(name);
        if (!data[name]) {
          const label = getLabelText(formEl, input);
          errors.push({ field: name, message: `${label} is required` });
        }
      } else if (input.type === 'checkbox') {
        if (!input.checked) {
          const label = getLabelText(formEl, input);
          errors.push({ field: input.name, message: `${label} is required` });
        }
      } else if (!input.value.trim()) {
        const label = getLabelText(formEl, input);
        errors.push({ field: input.name, message: `${label} is required` });
      }
    });

    // Email validation
    formEl.querySelectorAll('input[type="email"]').forEach(function(input) {
      if (input.value && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(input.value)) {
        const label = getLabelText(formEl, input);
        errors.push({ field: input.name, message: `${label} must be a valid email` });
      }
    });

    // Number min/max
    formEl.querySelectorAll('input[type="number"]').forEach(function(input) {
      if (input.value) {
        const val = parseFloat(input.value);
        if (input.min && val < parseFloat(input.min)) {
          errors.push({ field: input.name, message: `${getLabelText(formEl, input)} must be at least ${input.min}` });
        }
        if (input.max && val > parseFloat(input.max)) {
          errors.push({ field: input.name, message: `${getLabelText(formEl, input)} must be at most ${input.max}` });
        }
      }
    });

    return errors;
  }

  function getLabelText(formEl, input) {
    if (input.type === 'radio') {
      const fieldset = input.closest('fieldset');
      if (fieldset) {
        const legend = fieldset.querySelector('legend');
        if (legend) return legend.textContent.replace('*', '').trim();
      }
    }
    const label = formEl.querySelector(`label[for="${input.id}"]`);
    return label ? label.textContent.replace('*', '').trim() : input.name;
  }

  function showErrors(formEl, errors) {
    const messageEl = formEl.querySelector('.form-message');
    if (messageEl && errors.length > 0) {
      messageEl.textContent = '';
      errors.forEach(function(e, i) {
        if (i > 0) messageEl.appendChild(document.createElement('br'));
        messageEl.appendChild(document.createTextNode(e.message || e));
      });
      messageEl.className = 'form-message mt-4 p-4 bg-red-50 text-red-700 rounded-lg';
    }
  }
})();
