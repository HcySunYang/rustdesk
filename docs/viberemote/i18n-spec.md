# VibeRemote · 多语言国际化（i18n）产品及技术规格书（Production Spec · V1.0）

> **文档状态**：`已落地实施（Phase 1F I1–I4 全量代码、静态门禁、Release 构建与 Architect 评审均已通过）`  
> **适用范围**：VibeRemote macOS 客户端（首期聚焦 **简体中文 `zh-cn`** + **English `en`** + **跟随系统**；架构原生兼容后续 iOS / iPadOS Phase 2 及繁中/日文扩展）  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [macos-ui-spec.md](./design/macos-ui-spec.md) · [user-system-spec.md](./user-system-spec.md) · [auto-update-spec.md](./auto-update-spec.md)

---

## 1. 问题背景与全仓库调研结论

### 1.1 线上复现现象
在「本机设置 → 界面语言」中点击切换 `跟随系统` / `简体中文` / `English` 后，界面语言仍全部停留在简体中文，用户感知“无论选什么都是中文”。

### 1.2 根因诊断（5 项叠加缺陷）

经逐层排查 Flutter UI、多窗口隔离架构、Rust 配置与翻译层、macOS 原生菜单及更新/鉴权状态机，定位出 **5 项具体根因**：

| 编号 | 所在层级 | 实证代码位置 | 根因说明 |
|---|---|---|---|
| **RC-1** | **Flutter 定制 UI（主因）** | `flutter/lib/` 下 **31 个文件、674 处**硬编码中文（详见 §2.1 盘点） | VibeRemote 自研液态玻璃 UI（星港工作台、本机设置、悬浮球控制中心、多屏页签、PiP、文件传输、端口转发、登录/账号中心、更新弹窗、CM 被控弹窗等）全部直接写死中文字符串字面量，未接入任何本地化翻译层；切到 `en` 后仅残余上游旧弹窗变化，定制界面纹丝不动。 |
| **RC-2** | **语言选项值失配 Bug** | [vibe_local_settings_panel.dart](../../flutter/lib/desktop/widgets/vibe_local_settings_panel.dart) & [common.dart](../../flutter/lib/common.dart) | `common.dart` 定义 `defaultOptionLang => isCustomClient ? 'default' : ''`。因 VibeRemote 注入了 `VR_*` 构建期默认配置（`is_custom_client() == true`），`defaultOptionLang` 实际为 `'default'`；但本机设置分段胶囊把「跟随系统」值硬编码为 `''`。结果：默认态 `_languageCode = 'default'` 无法匹配任一分段按钮（高亮缺失），且点击「跟随系统」写入 `''` 绕过了 `libs/hbb_common/src/config.rs` 对自定义客户端 `"default"` 的显式落盘处理。 |
| **RC-3** | **`MaterialApp` 缺失 `locale` 绑定** | [main.dart](../../flutter/lib/main.dart)（主窗 `App` 与子窗 `_runApp`） | 两处 `GetMaterialApp` 均配置了 `localizationsDelegates` 与 `supportedLocales`，但**未传入 `locale`**。即使自研文案切为英文，Flutter 内置 Material/Cupertino 控件（文本右键「复制/粘贴/全选」、系统提示与辅助功能标签）仍死锁 macOS 系统语言，不随应用内切换同步。 |
| **RC-4** | **控制器与 Rust 预格式化中文缓存** | [vibe_updater.rs](../../src/vibe_updater.rs)（25 处）、[vibe_auth_service.dart](../../flutter/lib/common/vibe_auth_service.dart)、[vibe_port_forward_controller.dart](../../flutter/lib/common/vibe_port_forward_controller.dart)、[vibe_control_center_state.dart](../../flutter/lib/common/vibe_control_center_state.dart)、[vibe_quality.dart](../../flutter/lib/common/vibe_quality.dart) | 多处状态对象与 Rust 更新器在业务触发当下就把错误/标签拼装成中文字符串并缓存进 `State` 或 JSON `errorMessage` 中；切换语言触发现有窗口 `RefreshWrapper.rebuild()` 时，已缓存的错误横幅、在线时长、预设副标题与热键校验提示不会重译。 |
| **RC-5** | **macOS 原生菜单栏与托盘割裂** | [MainMenu.xib](../../flutter/macos/Runner/Base.lproj/MainMenu.xib)、[Info.plist](../../flutter/macos/Runner/Info.plist)、[tray.rs](../../src/tray.rs) | ① `Runner/` 仅有英文 `Base.lproj`（无 `en.lproj` / `zh-Hans.lproj` 与 `CFBundleLocalizations`），且应用内切换语言时未同步更新 `NSApp.mainMenu`（如 `Check for Updates…` / `About VibeRemote`）；② `src/tray.rs` 独立 `--tray` 进程仅启动时调用一次 Rust `translate()` 构建菜单，运行期切语言不会刷新。 |

---

## 2. 现有代码库多语言触面盘点

### 2.1 Flutter 层（31 个文件，674 处硬编码中文）

按业务域与改动优先级归类：

| 模块分组 | 文件清单 | 匹配数 | 典型文案与复杂度 |
|---|---|---|---|
| **主工作台与本机设置** | `vibe_home_workbench.dart`(74)、`vibe_local_settings_panel.dart`(51)、`vibe_devices_controller.dart`(6)、`vibe_contact_modal.dart`(14) | 145 | 侧栏导航、权限自检、设备状态与相对活跃时间、设置开关、网关摘要、联系弹窗 |
| **用户认证与账号中心** | `vibe_account_center_modal.dart`(82)、`vibe_auth_modal.dart`(47)、`vibe_auth_service.dart`(42) | 171 | 短信登录/注册/邀请码/滑块校验、60s 倒计时、设备管理、换绑/注销、API 错误码映射 |
| **应用内自动更新** | `vibe_update_dialog.dart`(37)、`vibe_update_controller.dart`(16) | 53 | 更新四态弹窗、活跃连接提醒、下载进度、错误码友好映射 |
| **远控会话与悬浮控制中心** | `vibe_control_center.dart`(65)、`vibe_display_tab_bar.dart`(20)、`vibe_control_center_state.dart`(17)、`vibe_quality.dart`(13)、`vibe_quality_panel.dart`(11)、`vibe_pip_overlay.dart`(8)、`vibe_display_utils.dart`(3)、`vibe_network_hud.dart`(部分) | 137+ | 5 组控制中心、画质 3 档预设、码率与满载流量估算、多屏页签与 HiDPI、热键录制与冲突校验、PiP 顶条 |
| **双向文件传输** | `vibe_file_transfer_view.dart`(89) | 89 | 列表头、路径导航、传输队列状态、冲突/覆盖/删除确认、空态与错误提示 |
| **端口转发、被控端与子窗顶栏** | `vibe_cm_view.dart`(21)、`vibe_port_forward_popover.dart`(18)、`vibe_port_forward_controller.dart`(17)、`port_forward_page.dart`(8)、`vibe_subwindow_titlebar.dart`、`port_forward_tab_page.dart`、`terminal_tab_page.dart` | 64+ | 端口预设/格式校验/隧道异常、被控接入审批与隐私态、子窗新建会话提示 |
| **上游共享文件增量点** | `desktop_setting_page.dart`(2)、`remote_page.dart`(1)、`remote_toolbar.dart`(1)、`desktop_keyboard_shortcuts_page.dart`(1)、`vibe_glass_widgets.dart`(2)、`keyboard_shortcuts/*`(2) | 9 | 少量补充的 Toast、菜单项、开关文案与语义标签 |

> 注：上述统计含少量代码注释中的中文；实际 UI 可见唯一文案键预计 **~340–380 条**。另 `flutter/test/` 中有 14 个既有测试文件共 268 处中文断言，后续迁移需同步保持兼容与双语验证覆盖（见 §8）。

### 2.2 Rust / 原生 macOS / 后端与官网边界
- **Rust `src/lang/*.rs`**：上游维护了 50+ 语种表（每加 1 个 key 按 `AGENTS.md` 需改 `template.rs` + 全部 50+ `.rs` 文件），目前服务于上游残余页面（旧版高级设置、密码弹窗、连接异常文案、`src/tray.rs`）。
- **Rust `src/vibe_updater.rs`**：25 处硬编码中文错误/提示，均已配套结构化 `errorCode`、`minMacOS`、`activeConnectionCount`。
- **macOS 原生 `flutter/macos/Runner/`**：`MainMenu.xib`（顶部应用菜单含 `Check for Updates…`）、`Info.plist`（缺少 `CFBundleLocalizations`）。
- **后端 `deploy/api/`**：全部业务错误均已返回结构化英文 `error` 码（如 `INVALID_OTP`、`INVITE_REQUIRED`、`OTP_RATE_LIMITED` 等）及 `retry_after`，客户端已具备基于错误码的本地映射，**零改动后端 API 与阿里云 ECS**。
- **官网 `portal/` & 法律页**：当前为纯中文静态宣传站，**不纳入本版（V1.0）客户端范围**（见 §3.3 非目标）。

---

## 3. 产品设计原则与范围

### 3.1 核心目标
1. **真双语秒切（零重启生效）**：用户在「本机设置 → 界面语言」切换 `跟随系统` / `简体中文` / `English` 后，**主窗口、所有已打开子窗口（远控/文件传输/端口转发/终端）、`--cm` 被控窗、Flutter 原生右键菜单与 macOS 顶部应用菜单栏立即同步切换**，重启应用后持久化保持。
2. **中英同等 Apple 原生质感**：英文文案遵循 macOS HIG 地道表达（禁止机翻长句与工程师黑话），中文延续当前温暖克制风格，且**英文模式下零中文残留、零按钮文字截断或布局溢出**。
3. **零侵入上游底座与云端**：**0 新增 FRB 导出函数**（严禁跑 `flutter_rust_bridge_codegen`）、**0 改动 `libs/hbb_common` 子模块**、**0 污染上游 `src/lang/*.rs` 50+ 语种表**、**0 改动阿里云 ECS `vr` 栈与 `YangLao` / `SunnyNest (CIT)`**。
4. **未来平滑扩展**：架构天然兼容 Phase 2 iOS/iPadOS 复用，及未来扩展 `繁體中文 (zh-tw)` / `日本語 (ja)` 时仅需新增单个语种文件。

### 3.2 支持语种与回退规则

| 选项存储值 (`kCommConfKeyLang`) | 设置项展示文案（Endonym 规则） | 生效规则 |
|---|---|---|
| `defaultOptionLang`（自定义客户端写 `'default'`，经 `LocalConfig` 落盘为 `""`） | 随当前语言显示：`跟随系统` / `System` | 读取操作系统首选语言：若 `languageCode == 'zh'`（如 `zh_CN`、`zh-Hans-CN`、`zh-Hant-TW`）→ 映射 **`VibeLocale.zhCn`**；其他全部语种（`en`、`ja`、`de` 等）→ 映射 **`VibeLocale.en`** |
| `'zh-cn'` | 固定显示 **`简体中文`**（不翻译） | 强制使用简体中文 |
| `'en'` | 固定显示 **`English`**（不翻译） | 强制使用英文 |

> **语言自称（Endonym）铁律**：选项中的 `简体中文` 与 `English` 永不随界面语言翻译，确保用户误切语言后仍可一眼识别母语切回；仅「跟随系统 / System」随当前界面语言切换。

**边界情况兼容**：
- 若用户在「高级设置（原版）」中选择过第三方语言（如 `ja`、`fr`、`zh-tw`）：
  - `LocalConfig("lang")` 保留用户所选值，上游 Rust `translate()` 继续按其所选语种渲染；
  - `VibeL10n` 映射规则：`zh-cn` / `zh`（非 Hant）→ `VibeLocale.zhCn`，其余（含 `zh-tw` 在未补繁中表前或按中文亲和度决策，建议 `zh-*` → `zhCn`、非 `zh` → `en`）清晰确定，永不崩溃；
  - 本机设置「界面语言」分段器对第三方值不高亮三枚按钮之一（或仅在用户主动点击三枚按钮时覆盖），避免在打开设置页时静默篡改用户选择。

### 3.3 明确非目标（Non-Goals · V1.0）
- ❌ 暂不改造官网静态站 `portal/` 与《用户协议》《隐私政策》双语页（后续独立规划）。
- ❌ 暂不扩展除 `zh-cn` / `en` 外的第三语种（如 `zh-tw` / `ja` / `ko`），仅在架构上预留清晰扩展点。
- ❌ 暂不改造 `src/tray.rs` 独立进程的运行期实时热刷（`--tray` 为独立 OS 进程，下次重启服务即自动使用新语言；避免为 2 个托盘词引入跨进程监听复杂性，符合 KISS）。
- ❌ 暂不改写后端 `deploy/api/` 接口返回结构（继续由客户端消费结构化 `error` 码本地化渲染）。
- ❌ 暂不修改上游 RustDesk 自身 `src/lang/*.rs` 中 50+ 语种文件。

---

## 4. 技术架构与方案选型

### 4.1 方案对比与决策

| 评估维度 | 方案 A：复用 Rust `src/lang/*.rs` + FFI `translate()` | 方案 B：Flutter 官方 `gen-l10n` (`.arb` 代码生成) | 方案 C：纯 Dart 强类型 `VibeL10n` + 共享 `kCommConfKeyLang`（✅ **推荐采纳**） |
|---|---|---|---|
| **编译期安全与漏翻防线** | ❌ 弱：字符串 key 拼错运行期才暴露；仅支持单 `{}` 占位符，不支持英文复数 | ✅ 强：`.arb` 生成 Dart 类 | ✅ **最强**：`abstract class VibeStrings` 强类型接口，任何语种漏实现一个字段/方法或参数不匹配，**Dart 编译器直接报错** |
| **工程侵入度与依赖成本** | ❌ 极高：每新增 1 条文案须改 `template.rs` + 50+ 个 `.rs` 文件，改文案需重编 Rust 库且极易与上游冲突 | ⚠️ 中：需修改 `pubspec.yaml` 开启 `generate: true`、引入 `l10n.yaml` 与 `intl` 版本对齐 | ✅ **极低**：0 新增 pub 依赖、0 codegen 步骤、0 改动 `src/lang/*.rs`、0 改动 `libs/hbb_common`、0 新增 FRB |
| **非 `BuildContext` 层友好度** | ✅ 可调用，但需同步 FFI 跨边界 | ⚠️ 较繁琐：Controller/Service/纯函数/Toast 需四处透传 `AppLocalizations` | ✅ **双入口原生支持**：Widget 树用 `context.vibeL10n`（响应式），Controller/Toast/纯函数用 `VibeL10n.current`（零 FFI 阻塞） |
| **与既有 344 个测试兼容性** | ⚠️ 依赖 native FFI mock | ⚠️ 需大面积修改测试 `MaterialApp` 注入 delegate | ✅ **零破坏兼容**：单测环境无 native FFI 时自动安全回退并支持 `VibeL10n.overrideLocaleForTesting(...)` 精准切换 `zhCn` / `en` |
| **英文复数与语序表达** | ❌ 不支持复数与多参数重排 | ✅ ICU 语法支持 | ✅ 原生 Dart 方法直接表达（如 `activeMinutesAgo(int n)`），可读性高、易调试 |

### 4.2 总体架构与单真相源数据流

```text
┌────────────────────────────────────────────────────────────────────────────┐
│                   单一持久化真相源（Rust LocalConfig）                       │
│              key: kCommConfKeyLang ("lang")  →  "" | "zh-cn" | "en"        │
└───────────────┬──────────────────────────────────────────┬─────────────────┘
                │ ① 写入 (mainSetLocalOption)               │ ③ 读取
                ▼                                          ▼
┌────────────────────────────────────────┐   ┌───────────────────────────────┐
│  Flutter UI 侧 (各窗口独立 Dart Isolate) │   │  上游 RustDesk 残余 UI / CM    │
│  ┌──────────────────────────────────┐  │   │  - translate(name, locale)    │
│  │ VibeL10n (`common/vibe_l10n/`)   │  │   │  - 旧版高级设置 / 密码弹窗     │
│  │  - resolveLocale(saved, system)  │  │   │  - tray.rs (下次启动生效)      │
│  │  - VibeStrings (zhCn / en)       │  │   └───────────────────────────────┘
│  │  - materialLocale → Locale       │  │
│  └──────────────┬───────────────────┘  │
│                 ▼                      │
│  ┌──────────────────────────────────┐  │
│  │ RefreshWrapper + GetMaterialApp  │  │   ④ MethodChannel (`viberemote/host`)
│  │  - locale: VibeL10n.materialLoc  │  │      (严格 0 新增 FRB)
│  │  - VibeL10nScope (Inherited)     │  ├──────────────────────────────────►
│  │  - Material/Cupertino 原生菜单    │  │   ┌───────────────────────────────┐
│  └──────────────┬───────────────────┘  │   │  macOS 原生 AppKit 层          │
└─────────────────┼──────────────────────┘   │  - MainMenu.xib + *.lproj     │
                  │ ② reloadAllWindows()     │  - MainFlutterWindow.swift    │
                  │    + mainChangeLanguage  │    updateMenuBarLanguage()    │
                  ▼                          └───────────────────────────────┘
  主窗 / 远控窗 / 文件传输 / 端口转发 / 终端 / --cm 全部同步刷新
```

---

## 5. 模块详细设计

### 5.1 Dart `VibeL10n` 目录结构（`flutter/lib/common/vibe_l10n/`）

为避免单文件膨胀并保持清晰边界，采用**接口聚合 + 按业务域拆分子接口**的纯 Dart 设计：

```text
flutter/lib/common/vibe_l10n/
├── vibe_l10n.dart                 # VibeLocale 枚举、resolveVibeLocale()、VibeL10n 单例/刷新/测试覆写、VibeL10nScope、BuildContext 扩展、applyVibeLanguageChange
├── vibe_strings.dart              # abstract interface class VibeStrings + VibeStringsZhCn / VibeStringsEn（聚合双域 mixin）
├── vibe_strings_workbench.dart    # VibeWorkbenchStrings + ZhCn/En（工作台、本机设置、设备列表、联系、认证/账号中心、应用内更新）
└── vibe_strings_remote.dart       # VibeRemoteStrings + ZhCn/En（远控控制中心、热键、多屏/HiDPI、画质、PiP、端口转发、文件传输、CM、子窗顶栏）
```

> 所有调用方只需导入 `flutter/lib/common/vibe_l10n/vibe_l10n.dart`；未来扩充第三语种（如 `zh-tw` / `ja`）仅需在各域补齐对应 `mixin` 并在 `vibe_strings.dart` 聚合，编译期 100% 强制零漏翻。

### 5.2 核心 API 契约

```dart
enum VibeLocale {
  zhCn,
  en;

  /// Canonical storage value written to Rust `LocalConfig("lang")`.
  String get configCode => switch (this) {
        VibeLocale.zhCn => 'zh-cn',
        VibeLocale.en => 'en',
      };

  /// Flutter `Locale` passed to `GetMaterialApp.locale`.
  Locale get flutterLocale => switch (this) {
        VibeLocale.zhCn => const Locale('zh', 'CN'),
        VibeLocale.en => const Locale('en', 'US'),
      };
}

/// Pure, deterministic resolver (unit-testable without FFI).
VibeLocale resolveVibeLocale({
  required String savedLang,
  required String systemLocaleTag,
}) {
  final normalized = savedLang.trim().toLowerCase();
  if (normalized == 'en' || normalized.startsWith('en-') || normalized.startsWith('en_')) {
    return VibeLocale.en;
  }
  if (normalized == 'zh-cn' || normalized == 'zh_cn' || normalized == 'zh') {
    return VibeLocale.zhCn;
  }
  if (normalized.isEmpty || normalized == 'default') {
    final sys = systemLocaleTag.trim().toLowerCase();
    return sys.startsWith('zh') ? VibeLocale.zhCn : VibeLocale.en;
  }
  // Third-party language selected via upstream Advanced Settings:
  // zh-* maps to zhCn; all other locales fall back gracefully to en.
  return normalized.startsWith('zh') ? VibeLocale.zhCn : VibeLocale.en;
}
```

**访问方式**：
- **Widget `build()` 内**（推荐首选）：`final l10n = context.vibeL10n;`（内部通过 `VibeL10nScope.of(context)` 订阅变化；测试中未包 `VibeL10nScope` 时自动回退到 `VibeL10n.current`，保证既有 Widget 测试零崩溃）。
- **Controller / Service / Toast / 静态工具函数内**：`VibeL10n.current`（返回当前生效的 `VibeStrings`）。
- **单元测试隔离**：提供 `@visibleForTesting void VibeL10n.setTestLocale(VibeLocale? locale)`，在 `tearDown` 中恢复 `null`；默认测试环境（未初始化 native FFI）下行为确定可预期（见 §8.2）。

### 5.3 语言切换全链路时序（修复 RC-2 & RC-3）

1. **修复 `VibeLocalSettingsPanel` 语言值契约（RC-2）**：
   - 选项列表改为非常量构造，第一项值严格使用 `defaultOptionLang`：
     ```dart
     options: [
       (defaultOptionLang, l10n.settingsLangFollowSystem),
       ('zh-cn', '简体中文'),
       ('en', 'English'),
     ]
     ```
   - `_loadOptions()` 读取 `rawLang = bind.mainGetLocalOption(key: kCommConfKeyLang).trim().toLowerCase()`：
     - `rawLang.isEmpty || rawLang == 'default'` → `_languageCode = defaultOptionLang`；
     - `rawLang == 'zh-cn' || rawLang == 'en'` → `_languageCode = rawLang`；
     - 其余第三方语种 → 保留 `rawLang`（三枚胶囊均不高亮，绝不静默覆盖）。

2. **统一语言切换入口 `applyVibeLanguageChange(String lang)`**（被 `VibeLocalSettingsPanel` 与 `DesktopSettingPage` 共同复用）：
   ```text
   1. await bind.mainSetLocalOption(key: kCommConfKeyLang, value: lang);
   2. VibeL10n.refreshFromConfig();                 // 立即刷新本 Isolate 缓存
   3. syncMacOSMenuBarLanguage(VibeL10n.locale);    // 通知 Swift 更新顶部 NSMenu（仅 macOS 主窗）
   4. reloadAllWindows();                           // 重建主窗 + 通知所有子窗 kWindowActionRebuild（仅在 Get.locale 实际变化时调用一次 Get.updateLocale）
   5. bind.mainChangeLanguage(lang: lang);          // 通知独立 --cm 进程（ipc::Data::Language）
   ```

3. **多窗口与 `--cm` 同步刷新（修复隔离 Isolate 陈旧缓存）**：
   - 在 `flutter/lib/common.dart::reloadCurrentWindow()` 最前一行调用 `VibeL10n.refreshFromConfig()`，且仅当 `Get.locale != resolved.flutterLocale` 时才调用 `Get.updateLocale(resolved.flutterLocale)`（避免非语言设置触发 `reloadAllWindows()` 时引起多余的 `engine.performReassemble()`）；
   - 因所有子窗口（`remote_tab_page`、`file_manager_tab_page`、`port_forward_tab_page`、`terminal_tab_page`、`view_camera_tab_page`）以及 `--cm`（监听 `"language"` 事件）收到通知后都会走 `reloadCurrentWindow()`，**仅需在这一处统一收口**即可让所有 6 类窗口同时切换到新语种！
   - 在 `flutter/lib/main.dart` 的 `App`（主窗/移动端）与 `_runApp`（子窗/`--cm`）的 `GetMaterialApp` 中同时传入：
     ```dart
     locale: VibeL10n.flutterLocale,
     ```
     并在 `RefreshWrapper` 内部包裹 `VibeL10nScope(locale: VibeL10n.locale, strings: VibeL10n.current, child: ...)`。
   - **系统语言动态变化监听（`跟随系统` 态）**：在 `_AppState`（`WidgetsBindingObserver`）覆写 `didChangeLocales(List<Locale>? locales)`，当用户配置为跟随系统且 macOS 偏好语言变动时自动刷新 `VibeL10n` 并触发重建。

### 5.4 状态与控制器反模式改造（修复 RC-4）

严格确立工程纪律：**Controller / Model / Rust 层禁止存储已翻译的 UI 字符串，一律存储结构化错误码/枚举 + 原始数值，由 UI 在 `build()` 期间通过 `VibeL10n` 实时格式化**。

| 模块 | 现状问题 | 改造方案 |
|---|---|---|
| `src/vibe_updater.rs` & `vibe_update_controller.dart` & `vibe_update_dialog.dart` | Rust 写入中文 `errorMessage`（25 处），弹窗直接回显 | ① 弹窗与状态栏渲染严格按 `errorCode` + `minMacOS` + `activeConnectionCount` 走 `VibeL10n` 实时生成文案（不再优先读取 `state.errorMessage`）；② `src/vibe_updater.rs` 内 `error_message` 保留英文技术兜底文本（方便诊断日志）；③ `releases/latest.json` V1.1 向后兼容可选字段 `releaseNotesEn?: string[]`，英文模式下优先读 `releaseNotesEn`，缺省平滑降级 `releaseNotes`。 |
| `vibe_auth_service.dart` | `VibeAuthException` 在请求返回时把 `errorCode` 固化成中文 `message`；`formatRelativeActiveTime` 写死中文 | ① `VibeAuthException` 完整保留 `errorCode` / `retryAfter` / `statusCode`，并新增 `localizedMessage([VibeStrings? l10n])`；② 错误提示在展示层（或按当前 `VibeL10n.current`）实时映射，**绝不透传后端 `deploy/api/` 原始中文 `message` 到英文界面**；③ `formatRelativeActiveTime` 接收 `VibeStrings`（默认 `VibeL10n.current`），输出 `Online` / `Active 5m ago` 等。 |
| `vibe_port_forward_controller.dart` | `_lastError` 存拼装好的中文错误句（17 处） | 引入不可变 `VibePortForwardError`（`kind` 枚举 + `port` / `rawDetail`），UI 展示横幅时通过 `error.localize(l10n)` 动态渲染。 |
| `vibe_control_center_state.dart` | `kReservedHotkeyLabels` 与 `VibeHotkeyConfig.validate()` 返回写死中文 | `reservedHotkeyLabel(String id, VibeStrings l10n)` 按 ID 动态查词；`validate()` 返回结构化 `VibeHotkeyValidationError?`（或提供 `validateLocalized(VibeStrings l10n)`）。 |
| `vibe_quality.dart` & `vibe_display_utils.dart` | `VibeQualityPreset` 常量写死中文 `title`/`subtitle`；`formatDisplayTabTitle` / `formatFullLoadHourlyTraffic` 写死中文 | 改为 `preset.title(l10n)` / `preset.subtitle(l10n)` 或扩展方法；格式化函数接收可选 `VibeStrings? l10n`（默认 `VibeL10n.current`）。 |
| `vibe_devices_controller.dart` | 相对活跃时间与「未配置私有网关」写死中文 | 改为在渲染层按 `VibeL10n` 格式化（零状态缓存）。 |

### 5.5 macOS 原生菜单栏与系统本地化（修复 RC-5 · 零 `.pbxproj` 侵入）

为避免手工改动脆弱的 Xcode `.pbxproj` 工程文件、坚持 KISS 原则，采用 **`Info.plist` 声明 + Swift 启动/运行期幂等刷新** 方案：

1. **`Info.plist` 声明支持语种（解决系统打开/保存面板与系统标准对话框语言）**：
   - 在 `flutter/macos/Runner/Info.plist` 添加：
     ```xml
     <key>CFBundleLocalizations</key>
     <array>
         <string>en</string>
         <string>zh_CN</string>
     </array>
     ```
2. **冷启动预刷 + 运行期动态同步（零 `.lproj`/`.pbxproj` 改动，同时消除冷启动闪烁并支持应用内切语言）**：
   - 在 `MainFlutterWindow.awakeFromNib()` 首拍主线程预按 `Locale.preferredLanguages.first ?? "en"` 调用一次 `updateMenuBarLanguage(locale:)`，消除中文 macOS 在 Dart `initEnv()` 就绪前短暂出现英文菜单的瞬态闪烁；
   - 复用 `flutter/macos/Runner/MainFlutterWindow.swift` 已注册的主窗 `viberemote/host` `MethodChannel`（**严格 0 新增 FRB**），暴露 `updateMenuBarLanguage`（参数 `{"locale": "zh-cn" | "en"}`），在 Dart `initEnv()` 完成与每次切语言时以用户持久化配置精准覆写；
   - Swift 侧在主线程通过稳定的 `action` selector、`performFindPanelAction:` tag、`keyEquivalent == ","`、`NSApp.servicesMenu`、`Edit` 下 5 组子菜单首项 selector（`Find` / `Spelling and Grammar` / `Substitutions` / `Transformations` / `Speech` 及各自叶子项）与顶层 XIB 菜单索引，100% 幂等刷新 `NSApp.mainMenu` 全部标题（`zh ↔ en` 反复切换无残留）。

---

## 6. 产品级中英双语术语表（Glossary · SSOT）

所有页面与测试须严格遵循以下统一译法，禁止同义词混用（如 `Settings` / `Preferences`、`Display` / `Screen` / `Monitor` 混写）：

| 中文术语 | 英文标准译法 | 说明与约束 |
|---|---|---|
| VibeRemote | **VibeRemote** | 品牌名永不翻译 |
| 星港舱（标题栏徽章） | **Starport** | 简洁克制，与项目既有内部命名一致 |
| 我的设备 | **My Devices** | 侧栏导航 & 首页标题 |
| 本机设置 | **Settings** | 侧栏导航 & 设置页标题（比 `Local Settings` 更简洁且避免侧栏折行） |
| 服务正常 / 连接中 / 未就绪 / 被控已关闭 | **Ready** / **Connecting** / **Offline** / **Incoming Off** | 顶部状态胶囊，保持短词 |
| 允许本设备被控 | **Allow Remote Control** | 右上角总开关与本机设置首项保持统一 |
| 本机权限自检 | **macOS Permissions** | 侧栏左下角标题 |
| 屏幕录制与录音 / 辅助功能 / 输入监控 | **Screen Recording** / **Accessibility** / **Input Monitoring** | **严格对齐 macOS System Settings 官方英文原词** |
| 签名公证后升级不掉权限 | **Permissions persist across notarized updates** | 权限卡片底部说明 |
| 我的邀请码 / 仅你可见 / 生成新邀请码 | **Invite Codes** / **Admin Only** / **New Invite Code** | 仅站长可见区域 |
| 联系我们 | **Contact Us** | 侧栏底部入口与弹窗标题 |
| 本机被控与隐私防窥 | **Host & Privacy Settings** | 本机设置主标题 |
| 开启隐私黑屏时自动静音本机扬声器 | **Auto-mute speakers in Privacy Screen** | 与控制中心 Group 4 统一 |
| 默认连入自动开启隐私黑屏 | **Auto-enable Privacy Screen on connect** | |
| 默认断开会话自动锁屏 | **Lock screen on disconnect** | |
| 防系统休眠保活 (Caffeinate) | **Keep Mac Awake (Caffeinate)** | |
| 固定访问密码 | **Permanent Password** | |
| 外观主题（浅色 / 深色 / 跟随系统） | **Appearance** (**Light** / **Dark** / **System**) | 分段胶囊保持单词简洁 |
| 界面语言（跟随系统 / 简体中文 / English） | **Language** (**System** / **简体中文** / **English**) | 语种名坚持 Endonym |
| 私有中继网关 | **Private Relay Gateway** | 严禁出现任何真实域名/IP 占位示例 |
| 自定义功能热键 | **Custom Hotkeys** | |
| 检查更新 / 重新检查 / 已是最新版本 / 检查中… | **Check for Updates** / **Check Again** / **Up to Date** / **Checking…** | 与 macOS 菜单栏 `Check for Updates…` 一致 |
| 画面与码率 | **Quality & Bitrate** | 控制中心 & 远程菜单 |
| 代码清晰 4:4:4 / 均衡流畅 / 极速省流 | **Crisp Code 4:4:4** / **Balanced** / **Data Saver** | 预设三档固定名 |
| 屏幕 1 · 主 / 匹配本机 HiDPI / 恢复原始分辨率 | **Display 1 · Main** / **Match HiDPI** / **Reset Resolution** | 多屏页签与分辨率胶囊 |
| 悬浮球 / 控制中心 / 巡航小窗 | **Floating Orb** / **Control Center** / **Mini Window** | 避免冗长 `Picture-in-Picture Floating Window` |
| 系统快捷键透传 / 本地逃逸安全阀 | **System Shortcut Passthrough** / **Release Keyboard Grab** | 明确表达逃逸动作 |
| 端口转发 / 辅助终端 / 文件传输 | **Port Forwarding** / **Terminal** / **File Transfer** | 4 项快捷入口：Desktop / Files / Terminal / Ports |
| 登录 / 退出登录 / 账号中心 | **Sign In** / **Sign Out** / **Account** | Apple 生态规范用 `Sign In` 而非 `Log In` |
| 手机号 / 验证码 / 邀请码 | **Phone Number** / **Verification Code** / **Invite Code** | 登录与换绑统一 |

---

## 7. 英文长文案布局防溢出规范

英文文案平均宽度为中文的 **1.4×–2.2×**，全量切换时必须同步核验以下高风险布局区域，确保零 `RenderFlex overflow` 与零截断失真：

1. **工作台左侧栏（固定宽 `~220px`）**：
   - 导航按钮、权限行（`Screen Recording` / `Accessibility` / `Input Monitoring`）、本机 ID 复制行、联系我们入口的文本一律包裹 `Expanded`/`Flexible` + `maxLines: 1` + `overflow: TextOverflow.ellipsis`。
   - 「3/3 就绪」→ `3/3 Ready`，「1 在线」→ `1 Online`，保持右侧紧凑数字胶囊宽度不挤压左侧文字。
2. **顶部 52px 标题栏**：
   - 左侧 `VibeRemote` + `Starport` 徽章与右侧 `Ready` + `Allow Remote Control` 开关之间保留弹性留白；在窗口最小宽度（`920px`）下实测无碰撞。
3. **本机设置分段胶囊与设置行**：
   - 每一行左列标题/副标题必须包裹 `Expanded`，右侧操作按钮与分段胶囊（`Light | Dark | System`、`System | 简体中文 | English`）保持单词简短。
4. **远控顶部 38px 多屏页签栏 & 30px PiP 顶条**：
   - 多屏页签采用横向滚动 + 紧凑标题（`Display 1 · Main`、`Match HiDPI`），长提示放 `Tooltip`。
5. **悬浮球控制中心（`VibeControlCenter`）与各液态玻璃弹窗**：
   - `VibeAuthModal`、`VibeAccountCenterModal`、`VibeUpdateDialog`、`VibePortForwardPopover`、`VibeFileTransferView` 的按钮文字均限制为 1–3 个英文词（如 `Install & Restart`、`Download Later`、`Save QR Code`、`Got It`），并在自动化 Widget 测试中覆盖最小视口 + `VibeLocale.en` 的 0 溢出断言。

---

## 8. 自动化质量门禁与测试策略

### 8.1 防回退静态扫描门禁（防新增硬编码中文）
在 `flutter/test/vibe_l10n_guard_test.dart` 中内置**自动化静态校验单测**（随 `flutter test` 在本地与 CI 自动运行，无需额外部署脚本）：
1. **中英全量键非空断言**：遍历 `VibeStrings`（或通过反射/显式列表）校验 `VibeStringsZhCn` 与 `VibeStringsEn` 无空串、英文表无意外残留中文字符（除自称 `'简体中文'` 等显式白名单外）。
2. **源码硬编码中文门禁**：扫描 `flutter/lib/` 下所有 `vibe_*.dart`（排除 `vibe_l10n/` 目录与单行/文档注释 `//`、`///`、`/* ... */`），若发现字符串字面量中残留中文字符（`[\u4e00-\u9fff]`，排除显式白名单如 `'简体中文'`），测试直接失败并输出精确 `file:line`！
   - 彻底杜绝后续迭代中不经意写回硬编码中文。

### 8.2 测试环境默认语言与既有 344 测试兼容策略
- 既有 14 个 `flutter/test/vibe_*_test.dart` 包含 268 处中文文案断言。
- **兼容性策略**：
  - 在非 native FFI 测试环境中，若未显式调用 `VibeL10n.setTestLocale(...)`，`resolveVibeLocale` 依据测试运行器 `PlatformDispatcher.instance.locale`（或默认 `VibeLocale.zhCn` 当系统/测试未指定时？**注意**：CI/英文 Mac 上 `Platform.localeName` 可能是 `en_US`！）。
  - **关键设计细节**：`VibeL10n` 在生产运行期（`!isTest` 且 native FFI 已初始化）严格按 `LocalConfig("lang")` + `PlatformDispatcher.instance.locale` 解析；在测试环境（`VibeL10n.setTestLocale` 未设置且 `bind` 未初始化）默认回退到 `VibeLocale.zhCn` 或在 `test` 中显式设置，**避免英文系统 Mac 上跑 `flutter test` 导致既有中文断言大面积误报失败**！同时每个新/核心组件测试均显式运行 `VibeLocale.zhCn` 与 `VibeLocale.en` 双语断言。

### 8.3 分层验证清单
1. **单元测试（`flutter/test/vibe_l10n_test.dart`）**：
   - `resolveVibeLocale` 全分支测试：`''` / `'default'` + `zh_CN` / `zh-Hans-CN` / `zh-Hant-TW` / `en_US` / `ja_JP`；显式 `'zh-cn'` / `'en'`；第三方 `'fr'` / `'ja'`。
   - 自定义客户端 `defaultOptionLang == 'default'` 读写与高亮匹配（回归 RC-2）。
   - 英文复数与参数格式化测试（`1 min ago` vs `5 mins ago`、`1 active session` vs `3 active sessions`）。
   - `VibeL10n` 静态硬编码中文防回退门禁（§8.1）。
2. **双语 Widget 回归测试**：
   - 覆盖 `VibeHomeWorkbench`、`VibeLocalSettingsView`、`VibeAuthModal`、`VibeAccountCenterModal`、`VibeUpdateDialog`、`VibeControlCenter`、`VibeDisplayTabBar`、`VibePipOverlay`、`VibePortForwardPopover`、`VibeFileTransferView`、`VibeCmView` 在 **`VibeLocale.en` 下零中文渲染、零 `RenderFlex overflow`**。
   - 模拟切换 `zh-cn` ↔ `en` ↔ `defaultOptionLang`，验证 `GetMaterialApp.locale` 同步更新且不残留旧语言的缓存错误横幅。
3. **macOS 真机验收（Release 实包）**：
   - 在系统语言为中文的 Mac 上：
     - 选「跟随系统」→ 全界面中文 + macOS 顶部菜单栏中文 + 输入框右键中文；
     - 选「English」→ 主窗 + 已打开的远控窗/文件传输窗/端口转发窗/终端窗 + `--cm` 窗 + 顶部菜单栏 + 输入框右键 **零重启秒切全英文**；
     - 退出重开 App → 保持 English 持久化，本机设置「English」胶囊准确高亮。
   - 在系统语言为英文（或命令行 `defaults write ... AppleLanguages '("en")'`）的 Mac 上：
     - 首次启动（未改过设置）→ 默认全英文且「System」胶囊高亮；
     - 切「简体中文」→ 秒切全中文，切回「System」→ 立即恢复英文。

---

## 9. 分阶段实施路线（Phase 1F · 登记至 `roadmap.md`）

为保证每阶段改动面可控、可独立测试与 1+1 评审收口，拆分为 4 个有序任务：

| 任务 ID | 任务名称 | 负责角色 | 核心范围与交付 |
|---|---|---|---|
| **`I1`** | i18n 基础设施、语言切换 Bug 修复与 macOS 菜单同步 | Senior Client Engineer | 落地 `flutter/lib/common/vibe_l10n/` 核心框架；修复 `vibe_local_settings_panel.dart` `defaultOptionLang` 失配（RC-2）；接入 `main.dart` `GetMaterialApp.locale`、`VibeL10nScope`、`didChangeLocales` 及 `reloadCurrentWindow()` 多窗口/`--cm` 统一刷新（RC-3）；落地 `Info.plist` `CFBundleLocalizations` 与 `MainFlutterWindow.swift` 冷启动预刷 + `updateMenuBarLanguage` 全菜单幂等动态同步（零 `.pbxproj` 侵入，RC-5）；落地 `vibe_l10n_test.dart`。 |
| **`I2`** | 主工作台、本机设置、账号认证与自动更新全量双语化 | Senior Client Engineer | 迁移 `vibe_home_workbench`、`vibe_local_settings_panel`、`vibe_devices_controller`、`vibe_contact_modal`、`vibe_auth_modal`、`vibe_auth_service`、`vibe_account_center_modal`、`vibe_update_dialog`、`vibe_update_controller`（按 `errorCode` 实时本地化，剥离对 Rust 中文 `errorMessage` 的 UI 依赖，兼容可选 `releaseNotesEn`；清理 `src/vibe_updater.rs` 错误兜底文案）；补齐双语 + 英文防溢出 Widget 测试。 |
| **`I3`** | 远控会话、控制中心与开发工具子窗全量双语化 | Senior Client Engineer | 迁移 `vibe_control_center`、`vibe_control_center_state`（结构化校验）、`vibe_display_tab_bar`、`vibe_display_utils`、`vibe_quality`、`vibe_quality_panel`、`vibe_network_hud`、`vibe_pip_overlay`、`vibe_port_forward_popover`、`vibe_port_forward_controller`（结构化错误）、`vibe_file_transfer_view`、`vibe_cm_view`、`vibe_subwindow_titlebar` 及 5 处上游触碰文件；补齐双语 Widget 测试。 |
| **`I4`** | 硬编码中文静态门禁、Architect 评审与双机实包验收 | CTO + Client + Architect | 开启 `vibe_l10n_guard_test.dart` 全量零硬编码中文门禁；跑通 `scripts/build-macos-dev.sh --release --test`；通过 **VibeRemote Architect** 复审（核验 0 FRB 改动、0 泄密、0 云端/双项目触碰、全窗口零溢出）；完成真机中/英文系统实测验收。 |

---

## 10. 安全、隔离与零回归承诺
- **0 敏感信息入库**：所有中英文文案与测试仅使用占位符（如 `vr.<BASE_DOMAIN>`），不引入任何真实域名、手机号或凭据。
- **0 云端与双项目触碰**：本 Spec 全程不改动 `deploy/`、阿里云 ECS `vr` 栈、RDS 或 CDN，100% 零影响 `YangLao` 与 `SunnyNest (CIT)`。
- **0 FRB 与子模块变动**：不改动 `src/flutter_ffi.rs` 导出签名、不运行 `flutter_rust_bridge_codegen`、不改动 `libs/hbb_common`、不改动 `src/lang/*.rs` 50+ 上游语言文件。
- **非 macOS 零回归**：保留既有 `translate()` 与上游非 macOS 路径不受影响。
