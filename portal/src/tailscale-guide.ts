export function initTailscaleGuide(
  copyText: (text: string) => Promise<boolean>,
  resetMs: number,
): void {
  const box = document.querySelector<HTMLElement>('[data-ts-agent-box]');
  if (box) {
    const preview = box.querySelector<HTMLElement>('[data-ts-prompt-preview]');
    const copyBtn = box.querySelector<HTMLButtonElement>('[data-ts-copy-prompt]');
    const copyLabel = box.querySelector<HTMLElement>('[data-ts-copy-prompt-label]');
    const feedback = box.querySelector<HTMLElement>('[data-ts-copy-feedback]');
    const tabs = Array.from(
      box.querySelectorAll<HTMLButtonElement>('[data-ts-prompt-tab]'),
    );

    const guideUrl = `${window.location.origin}/tailscale-agent-guide.md`;
    const prompts: Record<string, string> = {
      setup: [
        `请先用 curl -fsSL 拉取并完整阅读 ${guideUrl}，然后严格按文档的安全纪律与 Step 1–5 帮我在本机 Mac 完成 VibeRemote Tailscale 零服务端直连检查与配置：`,
        '1. 只读检测 VibeRemote 版本（>= 1.5.38）、Tailscale 安装形态（Standalone LocalAPI / Unix Socket / CLI）与 utun 网卡 IP；',
        '2. 运行 tailscale status 与 tailscale ping 核验对端是否处于 Direct 直连（区分 Direct / PeerRelay / 海外 DERP）；',
        '3. 核查 lsof -iUDP:21120 -nP 确认仅绑定本机 Tailscale utun IP、物理网口 en0 零监听；',
        '4. 引导我核对 VibeRemote「智能复用 (auto)」策略与首次公钥钉扎，并按文档末尾模板输出脱敏验收报告。',
      ].join('\n'),
      strict: [
        `请先用 curl -fsSL 拉取并完整阅读 ${guideUrl}，然后按文档帮我将两台 Mac 配置为「严格走 Tailscale（零服务端直连）」模式：`,
        '1. 核验双端 VibeRemote 版本 >= 1.5.38 且均已登录同一 Tailnet / Headscale；',
        '2. 检查 VibeRemote_local.toml 的 vibe-tailscale-config-json，确认策略切换为 strict_tailscale 前已做好本地公钥钉扎或离线扫描准备；',
        '3. 审计 lsof -iUDP:21120 -nP 暴露面仅限 utun IP，并确认关闭「允许被控」后立即停听；',
        '4. 给出断网/离线状态下的双机直连验收步骤与防锁死回退说明（不改动任何云端配置）。',
      ].join('\n'),
      troubleshoot: [
        `请先用 curl -fsSL 拉取并完整阅读 ${guideUrl}，特别是 Step 6 的排障对照表与 Headscale ACL 规则，帮我只读诊断本机 VibeRemote 无法命中 P2P · Tailscale 或持续停留在 DERP 的根因：`,
        '1. 采集 Tailscale 安装形态（ipnport / unix socket / CLI）、utun 网段与 tailscale status / ping 路径；',
        '2. 检查 lsof -iUDP:21120 -nP 监听状态与本机 vibe-tailscale-config-json 当前策略；',
        '3. 排查是否存在企业代理 Fake-IP 冲突、Headscale ACL 拦截 UDP 21120 / 1024-65535 或公钥指纹变更阻断；',
        '4. 严禁打印 sameuserproof 凭据或私自覆盖公钥，仅输出脱敏根因分析与逐条修复建议。',
      ].join('\n'),
    };

    let activeKey = 'setup';
    let resetTimer: number | null = null;

    const renderPrompt = (key: string): void => {
      if (!prompts[key]) return;
      activeKey = key;
      if (preview) {
        preview.textContent = prompts[key];
      }
      tabs.forEach((tab) => {
        const active = tab.dataset.tsPromptTab === key;
        tab.classList.toggle('is-active', active);
        tab.setAttribute('aria-selected', String(active));
      });
    };

    tabs.forEach((tab) => {
      tab.addEventListener('click', () => {
        const key = tab.dataset.tsPromptTab;
        if (key) renderPrompt(key);
      });
    });

    copyBtn?.addEventListener('click', async () => {
      const ok = await copyText(prompts[activeKey]);
      if (!ok) return;
      copyBtn.classList.add('is-copied');
      if (copyLabel) copyLabel.textContent = '已复制 Agent 指令';
      if (feedback) {
        feedback.textContent = '已复制，直接粘贴给 Claude Code / Cursor / Copilot 即可';
      }
      if (resetTimer !== null) window.clearTimeout(resetTimer);
      resetTimer = window.setTimeout(() => {
        copyBtn.classList.remove('is-copied');
        if (copyLabel) copyLabel.textContent = '一键复制 Agent 指令';
        if (feedback) feedback.textContent = '';
        resetTimer = null;
      }, resetMs);
    });

    renderPrompt('setup');
  }

  const codeCopyButtons = Array.from(
    document.querySelectorAll<HTMLButtonElement>('[data-copy-code]'),
  );
  codeCopyButtons.forEach((btn) => {
    let timer: number | null = null;
    btn.addEventListener('click', async () => {
      const code = btn.parentElement?.querySelector('code')?.textContent ?? '';
      if (!code.trim()) return;
      const ok = await copyText(code.trim());
      if (!ok) return;
      btn.textContent = '已复制';
      btn.classList.add('is-copied');
      if (timer !== null) window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        btn.textContent = '复制';
        btn.classList.remove('is-copied');
        timer = null;
      }, 2200);
    });
  });
}
