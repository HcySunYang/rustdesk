import './styles/tokens.css';
import './styles/layout.css';
import './styles/motion.css';

interface LatestRelease {
  version?: unknown;
  filename?: unknown;
  sizeLabel?: unknown;
  minMacOS?: unknown;
  url?: unknown;
}

const RELEASE_FETCH_TIMEOUT_MS = 4000;
const COPY_FEEDBACK_RESET_MS = 3200;

function initHeroDeck(): void {
  const deck = document.querySelector<HTMLElement>('.hero-deck');
  const pills = Array.from(
    document.querySelectorAll<HTMLButtonElement>('[data-deck-pill]'),
  );
  const cards = Array.from(
    document.querySelectorAll<HTMLElement>('[data-card]'),
  );
  if (!deck || pills.length === 0 || cards.length === 0) return;

  const total = pills.length;
  let current = Number(deck.dataset.active ?? 1);
  if (!Number.isInteger(current) || current < 0 || current >= total) {
    current = 1;
  }

  const setActive = (next: number, focusPill = false): void => {
    const normalized = ((next % total) + total) % total;
    current = normalized;
    deck.dataset.active = String(normalized);

    pills.forEach((pill) => {
      const idx = Number(pill.dataset.deckPill);
      const active = idx === normalized;
      pill.classList.toggle('is-active', active);
      pill.setAttribute('aria-pressed', String(active));
      if (active && focusPill) {
        pill.focus();
      }
    });

    cards.forEach((card) => {
      const idx = Number(card.dataset.card);
      const active = idx === normalized;
      card.classList.toggle('is-active-card', active);
      if (active) {
        card.setAttribute('aria-current', 'true');
      } else {
        card.removeAttribute('aria-current');
      }
    });
  };

  pills.forEach((pill) => {
    pill.addEventListener('click', () => {
      setActive(Number(pill.dataset.deckPill));
    });
    pill.addEventListener('keydown', (event) => {
      if (event.key === 'ArrowRight') {
        event.preventDefault();
        setActive(current + 1, true);
      } else if (event.key === 'ArrowLeft') {
        event.preventDefault();
        setActive(current - 1, true);
      }
    });
  });

  cards.forEach((card) => {
    card.addEventListener('click', () => {
      setActive(Number(card.dataset.card));
    });
    card.addEventListener('keydown', (event) => {
      if (event.key === 'Enter' || event.key === ' ') {
        event.preventDefault();
        setActive(Number(card.dataset.card));
      } else if (event.key === 'ArrowRight') {
        event.preventDefault();
        setActive(current + 1);
      } else if (event.key === 'ArrowLeft') {
        event.preventDefault();
        setActive(current - 1);
      }
    });
  });
}

function initExperienceStage(): void {
  const stage = document.querySelector<HTMLElement>('.exp-stage');
  const steps = Array.from(
    document.querySelectorAll<HTMLButtonElement>('[data-exp-step]'),
  );
  const panels = Array.from(
    document.querySelectorAll<HTMLElement>('[data-panel]'),
  );
  if (!stage || steps.length === 0 || panels.length === 0) return;

  let manualLockUntil = 0;

  const setActive = (index: number): void => {
    if (!Number.isInteger(index) || index < 0 || index >= panels.length) return;
    stage.dataset.active = String(index);

    steps.forEach((step) => {
      const active = Number(step.dataset.expStep) === index;
      step.classList.toggle('is-active', active);
      step.setAttribute('aria-pressed', String(active));
    });

    panels.forEach((panel) => {
      const active = Number(panel.dataset.panel) === index;
      panel.classList.toggle('is-active', active);
      panel.setAttribute('aria-hidden', String(!active));
    });
  };

  steps.forEach((step) => {
    step.addEventListener('click', () => {
      manualLockUntil = Date.now() + 900;
      setActive(Number(step.dataset.expStep));
    });
  });

  if (typeof IntersectionObserver === 'undefined') return;

  const desktopQuery = window.matchMedia('(min-width: 901px)');
  const visibility = new Map<number, number>();

  const observer = new IntersectionObserver(
    (entries) => {
      if (!desktopQuery.matches || Date.now() < manualLockUntil) return;

      entries.forEach((entry) => {
        const el = entry.target as HTMLElement;
        const idx = Number(el.dataset.expStep);
        if (!Number.isInteger(idx)) return;
        visibility.set(idx, entry.isIntersecting ? entry.intersectionRatio : 0);
      });

      let bestIdx = -1;
      let bestRatio = 0;
      visibility.forEach((ratio, idx) => {
        if (ratio > bestRatio) {
          bestRatio = ratio;
          bestIdx = idx;
        }
      });

      if (bestIdx >= 0) {
        setActive(bestIdx);
      }
    },
    {
      rootMargin: '-28% 0px -42% 0px',
      threshold: [0.15, 0.45, 0.75],
    },
  );

  steps.forEach((step) => observer.observe(step));
}

function isPlainShortString(value: unknown, maxLength: number): value is string {
  if (typeof value !== 'string') return false;
  const trimmed = value.trim();
  return (
    trimmed.length > 0 &&
    trimmed.length <= maxLength &&
    !/[\r\n<>]/.test(trimmed)
  );
}

function isSafeReleaseUrl(value: unknown): value is string {
  if (typeof value !== 'string') return false;
  if (value.includes('..') || value.length > 160) return false;
  return /^\/releases\/[A-Za-z0-9._-]+\.dmg$/.test(value);
}

async function hydrateLatestRelease(): Promise<void> {
  if (typeof fetch === 'undefined') return;

  const controller =
    typeof AbortController !== 'undefined' ? new AbortController() : null;
  const timer = controller
    ? window.setTimeout(() => controller.abort(), RELEASE_FETCH_TIMEOUT_MS)
    : null;

  try {
    const response = await fetch('/releases/latest.json', {
      cache: 'no-cache',
      signal: controller?.signal,
    });
    if (!response.ok) return;

    const payload: unknown = await response.json();
    if (!payload || typeof payload !== 'object') return;
    const data = payload as LatestRelease;

    if (isSafeReleaseUrl(data.url)) {
      document
        .querySelectorAll<HTMLAnchorElement>('[data-download-link]')
        .forEach((link) => link.setAttribute('href', data.url as string));
    }

    if (isPlainShortString(data.version, 24)) {
      const normalized = data.version.trim().startsWith('v')
        ? data.version.trim()
        : `v${data.version.trim()}`;
      document
        .querySelectorAll<HTMLElement>('[data-release-version]')
        .forEach((el) => {
          el.textContent = normalized;
        });
    }

    if (isPlainShortString(data.sizeLabel, 24)) {
      const label = data.sizeLabel.trim();
      document
        .querySelectorAll<HTMLElement>('[data-release-size]')
        .forEach((el) => {
          el.textContent = label;
        });
    }

    if (isPlainShortString(data.filename, 80)) {
      const filename = data.filename.trim();
      document
        .querySelectorAll<HTMLElement>('[data-release-filename]')
        .forEach((el) => {
          el.textContent = filename;
        });
    }

    if (isPlainShortString(data.minMacOS, 32)) {
      const minMacOS = data.minMacOS.trim();
      document
        .querySelectorAll<HTMLElement>('[data-release-macos]')
        .forEach((el) => {
          el.textContent = minMacOS;
        });
    }
  } catch {
    // Silent fallback to built-in static release metadata
  } finally {
    if (timer !== null) {
      window.clearTimeout(timer);
    }
  }
}

async function copyText(text: string): Promise<boolean> {
  if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      // Fall through to legacy textarea copy
    }
  }

  const textarea = document.createElement('textarea');
  textarea.value = text;
  textarea.setAttribute('readonly', '');
  textarea.style.position = 'fixed';
  textarea.style.opacity = '0';
  textarea.style.pointerEvents = 'none';
  document.body.appendChild(textarea);
  textarea.select();

  let copied = false;
  try {
    copied = document.execCommand('copy');
  } catch {
    copied = false;
  } finally {
    document.body.removeChild(textarea);
  }
  return copied;
}

function initMobileCopyLink(): void {
  const isTouchTablet =
    navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1;
  const isMobileUa =
    /iPhone|iPad|iPod|Android|Mobile/i.test(navigator.userAgent) ||
    isTouchTablet;

  if (isMobileUa) {
    document.documentElement.classList.add('is-mobile-ua');
  }

  const buttons = Array.from(
    document.querySelectorAll<HTMLButtonElement>('[data-copy-link]'),
  );
  if (buttons.length === 0) return;

  buttons.forEach((button) => {
    let resetTimer: number | null = null;
    const label = button.querySelector<HTMLElement>('[data-copy-label]');
    const feedback = button
      .closest('.hero__copy, .download-banner')
      ?.querySelector<HTMLElement>('[data-copy-feedback]');

    button.addEventListener('click', async () => {
      const shareUrl = `${window.location.origin}${window.location.pathname}`;
      const ok = await copyText(shareUrl);
      if (!ok) return;

      button.classList.add('is-copied');
      if (label) {
        label.textContent = '已复制链接';
      }
      if (feedback) {
        feedback.textContent = '已复制链接，请在 Mac 浏览器打开';
        feedback.classList.add('is-visible');
      }

      if (resetTimer !== null) {
        window.clearTimeout(resetTimer);
      }
      resetTimer = window.setTimeout(() => {
        button.classList.remove('is-copied');
        if (label) {
          label.textContent = '复制链接到 Mac 下载';
        }
        if (feedback) {
          feedback.classList.remove('is-visible');
        }
        resetTimer = null;
      }, COPY_FEEDBACK_RESET_MS);
    });
  });
}

function initContactModal(): void {
  const modal = document.getElementById('contact-modal');
  if (!modal) return;

  const openTriggers = Array.from(
    document.querySelectorAll<HTMLElement>('[data-contact-open]'),
  );
  const closeTriggers = Array.from(
    modal.querySelectorAll<HTMLElement>('[data-contact-close]'),
  );
  const closeButton = modal.querySelector<HTMLButtonElement>('.contact-modal__close');
  let lastTrigger: HTMLElement | null = null;

  const closeModal = (): void => {
    if (modal.hidden) return;
    modal.hidden = true;
    document.body.style.overflow = '';
    if (lastTrigger && typeof lastTrigger.focus === 'function') {
      lastTrigger.focus();
    }
    lastTrigger = null;
  };

  const openModal = (trigger: HTMLElement): void => {
    lastTrigger = trigger;
    modal.hidden = false;
    document.body.style.overflow = 'hidden';
    closeButton?.focus();
  };

  openTriggers.forEach((trigger) => {
    trigger.addEventListener('click', () => openModal(trigger));
  });

  closeTriggers.forEach((el) => {
    el.addEventListener('click', closeModal);
  });

  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !modal.hidden) {
      event.preventDefault();
      closeModal();
    }
  });
}

initHeroDeck();
initExperienceStage();
initMobileCopyLink();
initContactModal();
void hydrateLatestRelease();
