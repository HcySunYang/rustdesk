import './styles/tokens.css';
import './styles/layout.css';
import './styles/pages.css';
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

  const mobileQuery = window.matchMedia('(max-width: 768px)');
  const total = pills.length;
  let current = Number(deck.dataset.active ?? 1);
  if (!Number.isInteger(current) || current < 0 || current >= total) {
    current = 1;
  }
  let scrollRafId = 0;

  const scrollToCard = (index: number, smooth: boolean): void => {
    if (!mobileQuery.matches) return;
    const card = cards.find((el) => Number(el.dataset.card) === index);
    if (!card) return;
    const targetLeft = Math.max(
      0,
      card.offsetLeft - (deck.clientWidth - card.clientWidth) / 2,
    );
    const reduceMotion = window.matchMedia(
      '(prefers-reduced-motion: reduce)',
    ).matches;
    deck.scrollTo({
      left: targetLeft,
      behavior: smooth && !reduceMotion ? 'smooth' : 'auto',
    });
  };

  const setActive = (
    next: number,
    options: { focusPill?: boolean; scrollCarousel?: boolean; smooth?: boolean } = {},
  ): void => {
    const normalized = ((next % total) + total) % total;
    current = normalized;
    deck.dataset.active = String(normalized);

    pills.forEach((pill) => {
      const idx = Number(pill.dataset.deckPill);
      const active = idx === normalized;
      pill.classList.toggle('is-active', active);
      pill.setAttribute('aria-pressed', String(active));
      if (active && options.focusPill) {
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

    if (options.scrollCarousel) {
      scrollToCard(normalized, options.smooth ?? true);
    }
  };

  const syncFromMobileScroll = (): void => {
    scrollRafId = 0;
    if (!mobileQuery.matches) return;
    const deckCenter = deck.scrollLeft + deck.clientWidth / 2;
    let closestIdx = current;
    let closestDist = Number.POSITIVE_INFINITY;

    cards.forEach((card) => {
      const cardCenter = card.offsetLeft + card.clientWidth / 2;
      const dist = Math.abs(cardCenter - deckCenter);
      if (dist < closestDist) {
        closestDist = dist;
        closestIdx = Number(card.dataset.card);
      }
    });

    if (closestIdx !== current) {
      setActive(closestIdx);
    }
  };

  deck.addEventListener(
    'scroll',
    () => {
      if (!mobileQuery.matches || scrollRafId !== 0) return;
      scrollRafId = window.requestAnimationFrame(syncFromMobileScroll);
    },
    { passive: true },
  );

  pills.forEach((pill) => {
    pill.addEventListener('click', () => {
      setActive(Number(pill.dataset.deckPill), {
        scrollCarousel: true,
        smooth: true,
      });
    });
    pill.addEventListener('keydown', (event) => {
      if (event.key === 'ArrowRight') {
        event.preventDefault();
        setActive(current + 1, {
          focusPill: true,
          scrollCarousel: true,
          smooth: true,
        });
      } else if (event.key === 'ArrowLeft') {
        event.preventDefault();
        setActive(current - 1, {
          focusPill: true,
          scrollCarousel: true,
          smooth: true,
        });
      }
    });
  });

  cards.forEach((card) => {
    card.addEventListener('click', () => {
      setActive(Number(card.dataset.card), {
        scrollCarousel: true,
        smooth: true,
      });
    });
    card.addEventListener('keydown', (event) => {
      if (event.key === 'Enter' || event.key === ' ') {
        event.preventDefault();
        setActive(Number(card.dataset.card), {
          scrollCarousel: true,
          smooth: true,
        });
      } else if (event.key === 'ArrowRight') {
        event.preventDefault();
        setActive(current + 1, { scrollCarousel: true, smooth: true });
      } else if (event.key === 'ArrowLeft') {
        event.preventDefault();
        setActive(current - 1, { scrollCarousel: true, smooth: true });
      }
    });
  });

  const centerActiveOnMobile = (): void => {
    if (!mobileQuery.matches) return;
    window.requestAnimationFrame(() => {
      scrollToCard(current, false);
    });
  };

  centerActiveOnMobile();
  if (typeof mobileQuery.addEventListener === 'function') {
    mobileQuery.addEventListener('change', centerActiveOnMobile);
  }
}

function initExperienceStage(): void {
  const runway = document.querySelector<HTMLElement>('[data-exp-runway]');
  const sticky = document.querySelector<HTMLElement>('.exp-sticky');
  const stage = document.querySelector<HTMLElement>('.exp-stage');
  const steps = Array.from(
    document.querySelectorAll<HTMLButtonElement>('[data-exp-step]'),
  );
  const panels = Array.from(
    document.querySelectorAll<HTMLElement>('[data-panel]'),
  );
  if (!runway || !sticky || !stage || steps.length === 0 || panels.length === 0) {
    return;
  }

  const total = Math.min(steps.length, panels.length);
  const desktopQuery = window.matchMedia('(min-width: 901px)');
  let activeIndex = -1;
  let rafId = 0;
  let clickTargetY: number | null = null;
  let clickLockUntil = 0;

  const clearClickLock = (): void => {
    clickTargetY = null;
    clickLockUntil = 0;
  };

  const getNavHeight = (): number => {
    const nav = document.querySelector<HTMLElement>('.site-nav');
    return nav ? nav.getBoundingClientRect().height : 72;
  };

  const setActive = (index: number, localProgress = 1): void => {
    const clamped = Math.max(0, Math.min(total - 1, index));
    const clampedProgress = Math.max(0, Math.min(1, localProgress));

    if (clamped !== activeIndex) {
      activeIndex = clamped;
      stage.dataset.active = String(clamped);

      steps.forEach((step) => {
        const idx = Number(step.dataset.expStep);
        const active = idx === clamped;
        step.classList.toggle('is-active', active);
        step.setAttribute('aria-pressed', String(active));
        if (!active) {
          step.style.setProperty('--step-progress', idx < clamped ? '1' : '0');
        }
      });

      panels.forEach((panel) => {
        const active = Number(panel.dataset.panel) === clamped;
        panel.classList.toggle('is-active', active);
        panel.setAttribute('aria-hidden', String(!active));
      });
    }

    const activeStep = steps[clamped];
    if (activeStep) {
      activeStep.style.setProperty('--step-progress', clampedProgress.toFixed(4));
    }
  };

  const syncFromScroll = (): void => {
    rafId = 0;
    if (!desktopQuery.matches) return;

    if (clickTargetY !== null) {
      const arrived = Math.abs(window.scrollY - clickTargetY) <= 8;
      if (!arrived && performance.now() < clickLockUntil) {
        return;
      }
      clearClickLock();
    }

    const navH = getNavHeight();
    const rect = runway.getBoundingClientRect();
    const stickyH = sticky.getBoundingClientRect().height;
    const maxTravel = Math.max(1, rect.height - stickyH);
    const scrolled = Math.max(0, Math.min(maxTravel, navH - rect.top));
    const progress = scrolled / maxTravel;

    const scaled = progress * total;
    const idx = Math.min(total - 1, Math.floor(scaled));
    const localProgress = idx === total - 1 && progress >= 1 ? 1 : scaled - idx;
    setActive(idx, localProgress);
  };

  const scheduleSync = (): void => {
    if (rafId !== 0) return;
    rafId = window.requestAnimationFrame(syncFromScroll);
  };

  steps.forEach((step) => {
    step.addEventListener('click', () => {
      const idx = Number(step.dataset.expStep);
      if (!Number.isInteger(idx) || idx < 0 || idx >= total) return;

      // Mobile renders 4 self-contained story cards (all panels visible); tapping header is a no-op.
      if (!desktopQuery.matches) {
        return;
      }

      const navH = getNavHeight();
      const rect = runway.getBoundingClientRect();
      const runwayDocTop = window.scrollY + rect.top;
      const stickyH = sticky.getBoundingClientRect().height;
      const maxTravel = Math.max(1, rect.height - stickyH);
      const targetProgress = (idx + 0.5) / total;
      const targetY = Math.round(runwayDocTop - navH + targetProgress * maxTravel);

      setActive(idx, 0.5);
      const reduceMotion = window.matchMedia(
        '(prefers-reduced-motion: reduce)',
      ).matches;
      if (!reduceMotion) {
        clickTargetY = targetY;
        clickLockUntil = performance.now() + 750;
      }
      window.scrollTo({
        top: targetY,
        behavior: reduceMotion ? 'auto' : 'smooth',
      });
    });
  });

  const applyViewportMode = (): void => {
    if (desktopQuery.matches) {
      activeIndex = -1;
      syncFromScroll();
    } else {
      // Reveal all 4 paired panels to assistive technology on mobile vertical cards.
      panels.forEach((panel) => panel.setAttribute('aria-hidden', 'false'));
      steps.forEach((step) => step.removeAttribute('aria-pressed'));
    }
  };

  window.addEventListener('wheel', clearClickLock, { passive: true });
  window.addEventListener('touchstart', clearClickLock, { passive: true });
  window.addEventListener('scroll', scheduleSync, { passive: true });
  window.addEventListener('resize', scheduleSync, { passive: true });
  if (typeof desktopQuery.addEventListener === 'function') {
    desktopQuery.addEventListener('change', applyViewportMode);
  }

  applyViewportMode();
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

function initFeatureAnchorTabs(): void {
  const tabs = Array.from(
    document.querySelectorAll<HTMLAnchorElement>('[data-anchor-tab]'),
  );
  if (tabs.length === 0) return;

  const setActiveTab = (href: string): void => {
    tabs.forEach((tab) => {
      const active = tab.getAttribute('href') === href;
      tab.classList.toggle('is-active', active);
      if (active) {
        tab.setAttribute('aria-current', 'true');
      } else {
        tab.removeAttribute('aria-current');
      }
    });
  };

  tabs.forEach((tab) => {
    tab.addEventListener('click', () => {
      const href = tab.getAttribute('href');
      if (href) setActiveTab(href);
    });
  });

  if (typeof IntersectionObserver === 'undefined') return;
  const targets = tabs
    .map((tab) => tab.getAttribute('href'))
    .filter((href): href is string => Boolean(href && href.startsWith('#')))
    .map((href) => document.querySelector<HTMLElement>(href))
    .filter((el): el is HTMLElement => Boolean(el));

  if (targets.length === 0) return;

  const observer = new IntersectionObserver(
    (entries) => {
      const visible = entries
        .filter((entry) => entry.isIntersecting)
        .sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
      if (visible[0]?.target.id) {
        setActiveTab(`#${visible[0].target.id}`);
      }
    },
    { rootMargin: '-18% 0px -60% 0px', threshold: 0.05 },
  );

  targets.forEach((el) => observer.observe(el));
}

function initDeskSyncShowcase(): void {
  const root = document.querySelector<HTMLElement>('[data-desk-sync-showcase]');
  if (!root) return;

  const menubar = root.querySelector<HTMLElement>('[data-ds-menubar]');
  const capsule = root.querySelector<HTMLElement>('[data-ds-capsule]');
  const localState = root.querySelector<HTMLElement>('[data-ds-local]');
  const remoteState = root.querySelector<HTMLElement>('[data-ds-remote]');
  const buttons = Array.from(
    root.querySelectorAll<HTMLButtonElement>('[data-ds-scene]'),
  );
  if (buttons.length === 0) return;

  const scenes: Record<
    string,
    { menubar: string; capsule: string; tone: string; local: string; remote: string }
  > = {
    meeting: {
      menubar: '🔕 会议中 · 30m',
      capsule: '🔕 会议模式已开启 · 双机静音 + 勿扰（30m）',
      tone: 'amber',
      local: '已静音 · 勿扰开启',
      remote: '已静音 · 勿扰开启',
    },
    lock: {
      menubar: '🔒 已锁全桌 · 保活 30m',
      capsule: '🔒 已联动锁定两台 Mac · 插电保活 30m',
      tone: 'orbit',
      local: '真锁屏 · 已静音',
      remote: '退隐私屏 · 静音锁屏',
    },
    lunch: {
      menubar: '🌙 同步午休 · 已熄屏',
      capsule: '🌙 同步午休已触发 · 双机锁屏并熄屏省电',
      tone: 'orbit',
      local: '锁屏 · 300ms 熄屏',
      remote: '锁屏 · 熄屏 · 护电门禁',
    },
    wake: {
      menubar: '☀️ 已唤醒旁机亮屏',
      capsule: '☀️ 已唤醒对端 Mac 亮屏就绪（有线支持 WoL）',
      tone: 'success',
      local: '指纹解锁 · 恢复声音',
      remote: '屏幕点亮 · 就绪待解锁',
    },
  };

  const applyScene = (key: string): void => {
    const spec = scenes[key];
    if (!spec) return;
    if (menubar) menubar.textContent = spec.menubar;
    if (capsule) {
      capsule.textContent = spec.capsule;
      capsule.dataset.tone = spec.tone;
    }
    if (localState) localState.textContent = spec.local;
    if (remoteState) remoteState.textContent = spec.remote;
    buttons.forEach((btn) => {
      const active = btn.dataset.dsScene === key;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', String(active));
    });
  };

  buttons.forEach((btn) => {
    btn.addEventListener('click', () => {
      const key = btn.dataset.dsScene;
      if (key) applyScene(key);
    });
  });
}

initHeroDeck();
initExperienceStage();
initMobileCopyLink();
initContactModal();
initFeatureAnchorTabs();
initDeskSyncShowcase();
void hydrateLatestRelease();
