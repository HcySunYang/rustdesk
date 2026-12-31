import './styles/tokens.css';
import './styles/layout.css';
import './styles/pages.css';
import './styles/motion.css';
import { initTailscaleGuide } from './tailscale-guide';

interface LatestRelease {
  version?: unknown;
  filename?: unknown;
  sizeLabel?: unknown;
  minMacOS?: unknown;
  url?: unknown;
}

const RELEASE_FETCH_TIMEOUT_MS = 4000;
const COPY_FEEDBACK_RESET_MS = 3200;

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
    const defaultLabel = label?.textContent?.trim() || '复制链接到 Mac 下载 (.dmg)';
    const feedback = button
      .closest('.hero__copy, .platform-card, .download-banner')
      ?.querySelector<HTMLElement>('[data-copy-feedback]');

    button.addEventListener('click', async () => {
      const shareUrl = `${window.location.origin}${window.location.pathname}`;
      const ok = await copyText(shareUrl);
      if (!ok) return;

      button.classList.add('is-copied');
      if (label) {
        label.textContent = '已复制下载链接';
      }
      if (feedback) {
        feedback.textContent = '已复制链接，请在 Mac 浏览器中打开下载';
        feedback.classList.add('is-visible');
      }

      if (resetTimer !== null) {
        window.clearTimeout(resetTimer);
      }
      resetTimer = window.setTimeout(() => {
        button.classList.remove('is-copied');
        if (label) {
          label.textContent = defaultLabel;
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

function initDeskSyncShowcases(): void {
  const roots = Array.from(
    document.querySelectorAll<HTMLElement>('[data-desk-sync-showcase]'),
  );
  if (roots.length === 0) return;

  const scenes: Record<
    string,
    { menubar: string; tone: string; activeCapsule: string; liveNote: string }
  > = {
    meeting: {
      menubar: 'V · 会议中 28m · → MacBook Pro',
      tone: 'amber',
      activeCapsule: 'meeting',
      liveNote: '会议模式已开启 · 双机静音 + 勿扰',
    },
    lock: {
      menubar: 'V · 已锁全桌 · 双机静音',
      tone: 'indigo',
      activeCapsule: 'lock',
      liveNote: '已联动锁定 2 台 Mac 并静音',
    },
    lunch: {
      menubar: 'V · 同步午休 · 已熄屏省电',
      tone: 'indigo',
      activeCapsule: 'lock',
      liveNote: '同步午休已触发 · 双机锁屏并熄屏',
    },
    wake: {
      menubar: 'V · 已唤醒旁机 · 亮屏就绪',
      tone: 'mint',
      activeCapsule: 'wake',
      liveNote: '已顺带唤醒旁机亮屏就绪',
    },
  };

  roots.forEach((root) => {
    const menubar = root.querySelector<HTMLElement>('[data-ds-menubar]');
    const buttons = Array.from(
      root.querySelectorAll<HTMLButtonElement>('[data-ds-scene]'),
    );
    const capsules = Array.from(
      root.querySelectorAll<HTMLElement>('[data-ds-capsule-item]'),
    );
    const lockCapsule = root.querySelector<HTMLElement>(
      '[data-ds-capsule-item="lock"]',
    );

    if (buttons.length === 0) return;

    const applyScene = (key: string): void => {
      const spec = scenes[key];
      if (!spec) return;

      root.dataset.activeScene = key;

      if (menubar) {
        menubar.textContent = spec.menubar;
        menubar.dataset.tone = spec.tone;
      }

      if (lockCapsule) {
        lockCapsule.textContent =
          key === 'lunch'
            ? '同步午休已触发 · 双机锁屏并熄屏'
            : '已联动锁定 2 台 Mac 并静音';
      }

      buttons.forEach((btn) => {
        const active = btn.dataset.dsScene === key;
        btn.classList.toggle('is-active', active);
        btn.setAttribute('aria-pressed', String(active));
      });

      capsules.forEach((cap) => {
        const active = cap.dataset.dsCapsuleItem === spec.activeCapsule;
        cap.classList.toggle('is-highlighted', active);
      });
    };

    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        const key = btn.dataset.dsScene;
        if (key) applyScene(key);
      });
    });

    applyScene(root.dataset.activeScene || 'meeting');
  });
}

function initHeroRemoteWindow(): void {
  const remoteWin = document.querySelector<HTMLElement>('[data-hero-remote]');
  if (!remoteWin) return;

  const displayTabs = Array.from(
    remoteWin.querySelectorAll<HTMLButtonElement>('[data-display-tab]'),
  );
  const resBadge = remoteWin.querySelector<HTMLElement>('[data-display-res]');
  const docTitle = remoteWin.querySelector<HTMLElement>('[data-display-doc-title]');
  const docTag = remoteWin.querySelector<HTMLElement>('[data-display-doc-tag]');
  const ccPanel = remoteWin.querySelector<HTMLElement>('[data-cc-panel]');
  const ccOrb = remoteWin.querySelector<HTMLButtonElement>('[data-cc-orb]');
  const ccClose = remoteWin.querySelector<HTMLButtonElement>('[data-cc-close]');

  const displayPresets: Record<
    string,
    { res: string; title: string; tag: string }
  > = {
    main: {
      res: '2560×1440 · 高清',
      title: '季度产品规划与汇报',
      tag: '正在编辑',
    },
    ext: {
      res: '3840×2160 · 外接屏',
      title: '年度预算与排期总表',
      tag: '独立窗口',
    },
    virtual: {
      res: '2560×1600 · 虚拟屏',
      title: '扩展虚拟屏 · 资料对照',
      tag: '自动创建',
    },
  };

  displayTabs.forEach((tab) => {
    tab.addEventListener('click', () => {
      const key = tab.dataset.displayTab;
      if (!key || !displayPresets[key]) return;
      const preset = displayPresets[key];

      displayTabs.forEach((item) => {
        const active = item === tab;
        item.classList.toggle('is-active', active);
        item.setAttribute('aria-pressed', String(active));
      });

      if (resBadge) resBadge.textContent = preset.res;
      if (docTitle) docTitle.textContent = preset.title;
      if (docTag) docTag.textContent = preset.tag;
    });
  });

  const setControlCenterOpen = (open: boolean): void => {
    if (!ccPanel || !ccOrb) return;
    ccPanel.classList.toggle('is-collapsed', !open);
    ccOrb.setAttribute('aria-expanded', String(open));
    ccOrb.classList.toggle('is-open', open);
  };

  ccOrb?.addEventListener('click', () => {
    const isCollapsed = ccPanel?.classList.contains('is-collapsed') ?? false;
    setControlCenterOpen(isCollapsed);
  });

  ccClose?.addEventListener('click', () => {
    setControlCenterOpen(false);
  });

  const optionGroups = Array.from(
    remoteWin.querySelectorAll<HTMLElement>('[data-cc-group]'),
  );
  optionGroups.forEach((group) => {
    const btns = Array.from(
      group.querySelectorAll<HTMLButtonElement>('[data-cc-option]'),
    );
    btns.forEach((btn) => {
      btn.addEventListener('click', () => {
        btns.forEach((item) => {
          const active = item === btn;
          item.classList.toggle('is-active', active);
          item.setAttribute('aria-pressed', String(active));
        });
      });
    });
  });
}

function initUiSwitches(): void {
  const toggleSwitches = Array.from(
    document.querySelectorAll<HTMLButtonElement>('[data-ui-switch]'),
  );
  toggleSwitches.forEach((sw) => {
    sw.addEventListener('click', () => {
      const checked = sw.getAttribute('aria-checked') === 'true';
      const next = !checked;
      sw.setAttribute('aria-checked', String(next));
      sw.classList.toggle('is-on', next);
    });
  });
}

initMobileCopyLink();
initContactModal();
initFeatureAnchorTabs();
initDeskSyncShowcases();
initHeroRemoteWindow();
initUiSwitches();
initTailscaleGuide(copyText, COPY_FEEDBACK_RESET_MS);
void hydrateLatestRelease();
