# VibeRemote · Android App 产品与系统架构规格说明书（V2.0）

> **文档定位**：VibeRemote Android 端（**Android 9.0+ / API 28+，`arm64-v8a`**）的**产品与系统架构单一真相源（Architecture & Product Spec SSOT）**。
>
> **战略目标（双模架构）**：
> 1. **移动控制端（Apples-to-Apples 1:1 对标 iOS App）**：面向 Vibe Coding 与移动办公，复用既有 Flutter 移动端核心体验与 Rust P2P/传输引擎，并在 Android 原生优势域（VP9 I444 GPU 直出、无弹窗剪贴板、`PointerCapture` 真相对鼠标、单管线原生 PiP、长后台保活、折叠屏悬停）实现持平或超越。
> 2. **按需被控端（远程协助 / 家庭老人手机帮扶）**：保留并重构 Android 独有的系统级远程协助能力，默认关闭、零权限打扰；按需开启后，家人可从 **macOS / iOS / Android** 任一端一键远程看屏、触控点击、输入中文、返回主页、调节媒体音量与下拉通知栏。
>
> **关联文档**：[ios/spec.md](../ios/spec.md) · [ios/remote-ux-v2-spec.md](../ios/remote-ux-v2-spec.md) · [ios/clipboard-sync-spec.md](../ios/clipboard-sync-spec.md) · [PRD.md](../PRD.md) · [auto-update-spec.md](../auto-update-spec.md) · [p2p-traversal-spec.md](../p2p-traversal-spec.md) · [tailscale-reuse/spec.md](../tailscale-reuse/spec.md) · [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) · [i18n-spec.md](../i18n-spec.md)

---

## 1. 产品边界、平台约束与架构硬不变量

### 1.1 平台范围与目标运行环境
- **系统基线**：`minSdkVersion = 28`（Android 9.0+），`compileSdkVersion = 36`，`targetSdkVersion = 36`。
- **目标架构**：仅构建 **`aarch64-linux-android`（`arm64-v8a`）**，统一覆盖现代 Android 真机与 Apple Silicon 本机模拟环境。
- **设备形态**：Android 手机（含高刷 LTPO、挖孔与全面屏手势）、大折叠屏（内外屏切换与悬停模式）、Android 平板（分屏、自由多窗与桌面模式）。
- **分发通道**：Phase 1 通过自有官网（私有 OSS + 阿里云 CDN）发布直链 APK，并配套应用内五重安全自动更新；工程构建体系预留 `direct`（官网直链自更新）与 `play`（应用商店）双构建变体扩展点。

### 1.2 系统硬不变量（Hard Invariants）
1. **双模权限隔离（默认静默原则）**：App 默认以安静的移动控制端运行；未显式开启「允许本机被控」前，严禁申请屏幕共享、无障碍服务或悬浮窗权限，严禁启动被控监听服务。
2. **零新增 FRB & 上游子模块零侵入**：严禁新增 `flutter_rust_bridge` 导出符号或运行 codegen；严禁改动 `libs/hbb_common` 子模块。跨层能力严格复用既有通用 KV/事件通道、纹理注册接口、`MethodChannel`/`EventChannel` 及独立 C ABI / JNI 符号。
3. **全栈零 FFmpeg 多媒体架构**：Android 端不打包 FFmpeg 静态库，控制端解码与被控端编码全部直接对接 Android 原生 `MediaCodec` + NEON 加速软件编解码器，确保轻量化包体与低发热实时性能。
4. **跨端零回归与防劣化门禁**：Android 构建依赖与 `macOS`/`iOS` 物理隔离；既有跨端移动端组件保持向后兼容演进；任何共享 Rust 核心演进必须满足 macOS `L1`/`L2` 防劣化基准 `exit 0` 及全量单测与双静态守卫通过。
5. **公开 Fork 零泄密与网络安全边界**：
   - 源码仓仅保留公开默认包名与开发占位配置，生产包名与 Release Keystore 密钥资产严格隔离在本地未跟踪的 `0600` 权限凭据文件中；
   - 通过 `network_security_config` 全局禁止公网明文 HTTP，**仅对本机回环 `127.0.0.1` / `localhost` 放行明文**以支撑端口转发预览远程 H5。
6. **用户视角双语与零视觉劣化**：100% 中英双语通过强类型 `VibeL10n` 管理，Android 界面绝不出现跨平台错位文案或历史品牌残留；远控视频画布之上严禁引入每帧重算的 `BackdropFilter`。

---

## 2. 总体系统架构与分层职责

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                        Flutter 表现层（跨端高复用架构）                        │
│  · 统一 3-Tab 星港工作台: [我的设备] | [远程协助 (含 Android 本机被控大卡)] | [我的] │
│  · 暗房远控视口 (Darkroom V2.0):                                             │
│     - 控制 Mac: 双触控引擎 / 大指针 / 双模式键盘坞 / 快捷条 / 6 大操作子页     │
│     - 控制 Android 手机 (三端通用): 直触覆盖 / 竖屏自适应 / 手机导航控制坞     │
│  · 移动工具集: 端口转发 / 双向文件传输 (SAF) / 辅助终端 / 链路诊断 / 设置     │
├──────────────────────────────┬──────────────────────────────────────────────┤
│   VibeMobileHostChannel      │       既有 Rust FFI 通用通道（零新增 FRB）     │
│   (平台中性原生能力抽象层)     │   · 通用 KV 配置/指令通道 & 全局/会话事件流  │
│   · Android: android_host/   │   · 原生画布句柄注册通道 (bit 62 标识位)       │
│     android_events           │   · 应用内更新状态机事件流                     │
│   · SAF 文件通道职责隔离      │                                              │
├──────────────────────────────┼──────────────────────────────────────────────┤
│   Android 原生运行时层        │       Rust 核心引擎 (libviberemote_core.so)  │
│   (Kotlin + 薄 C++ GL 渲染)   │   · 双模网络核心: Client + Host 协议栈        │
│   · 单一状态机前台服务        │   · 全场景 P2P: L0–L5 / VRV1 / VRI1 / VRF1   │
│     (VibeForegroundService)  │     KCP / FEC / WSS 9443 / Tailscale (tun*)  │
│   · 控制端 5 大原生桥接组件   │   · 隔离端口转发 (127.0.0.1) / 终端 / 文件   │
│   · 被控端采集/硬编/输入注入  │   · 低延迟音频: cpal → oboe → AAudio 断流自愈 │
│   · 原生安装包签名指纹核验器  │   · 视频编解码调度: AndroidMc 编解码适配器    │
│                              │     + libvpx NEON VP9 I444                   │
│                              │   · 应用内自更新引擎 (前 4 重安全防线)         │
│  ┌───────────────────────────┴───────────────────────────────────────────┐  │
│  │        VibeAndroidVideoCanvas（原生 Underlay SurfaceView + GLES 3.0）  │  │
│  │  · 硬件解码直出: MediaCodec → SurfaceTexture → GL_TEXTURE_EXTERNAL_OES │  │
│  │  · 4:4:4 软解直出: 3-Slot Mailbox → 双 PBO → 3× GL_R8 (零 CPU 转 RGB) │  │
│  │  · 统一后处理: 1:1 Point / 9-tap Catmull-Rom / 5-tap CAS / Display P3 │  │
│  └───────────────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────────┘
```

### 2.1 分层所有权边界

| 层级 | 核心职责 | 严禁越界的行为 |
| :--- | :--- | :--- |
| **Flutter 表现层** | 承载全部跨平台 UI、手势物理模型、键盘坞、状态机编排、双语与主题系统；通过平台中性接口调用原生能力 | 禁止在 UI 层硬编码单平台私有通道名；禁止通过窗口级系统标志强行锁死软键盘；禁止在视频画布叠加 `BackdropFilter` |
| **Android 原生运行时层** | 负责系统级生命周期（单一前台服务、PiP、BAL 合规通知）、硬件能力（`MediaCodecList` 探测、`MediaCodec` 编解码、GLES 3.0 渲染、`PointerCapture`、`InputService` 无障碍注入）、安全校验（URL 白名单、APK 签名指纹） | 禁止在 Kotlin 侧引入 Protobuf 编解码依赖（JNI 边界一律传递轻量标量/原始字节）；禁止在后台静默启动 Activity；禁止未获用户开启被控前申请敏感权限 |
| **Rust 核心引擎** | 负责网络穿透与传输（P2P/WSS/Tailscale）、会话状态机、帧调度与编解码协商、音频播放与恢复、端口转发、更新器前四重防线与防劣化性能基线 | 禁止跨线程传递解码器内部易失裸指针；禁止新增 FRB 导出；禁止在未初始化应用上下文时触发平台硬件调用 |

---

## 3. 核心子系统架构设计

### 3.1 进程初始化与单一前台服务状态机（`VibeForegroundService`）

#### A. 进程级原生上下文初始化
- 在 `Application` 冷启动阶段一次性完成原生动态库加载与 `ndk_context`（绑定进程级 `ApplicationContext`）的幂等初始化，与被控服务生命周期彻底解耦，确保纯控制端模式下音频引擎（`oboe`/AAudio）、系统证书校验（`rustls`）与防休眠能力立即可用且无跨线程重置竞态。

#### B. 单一状态机前台服务架构
为严格满足 Android 14–16 前台服务类型（FGS Type）合规要求、规避 `dataSync` 6 小时系统硬超时与 `connectedDevice` 权限前置风险、并杜绝双服务通知栏冲突，**控制端会话保活与被控端远程协助宿主统一收口于单一服务 `VibeForegroundService`**：

- **Manifest 服务类型声明**：`specialUse | mediaProjection`（配套明确声明 `PROPERTY_SPECIAL_USE_FGS_SUBTYPE`）。
- **三位掩码状态机与单通知槽位（`NOTIFY_ID = 1`）**：

```text
                       ┌───────────────────────────────────────────┐
                       │         IDLE（服务未运行 / 无常驻通知）      │
                       └───────┬───────────────────────────┬───────┘
          远控建立（前台触发）   │                           │   用户开启「允许被控」
                               ▼                           ▼
          ┌────────────────────────────────┐   ┌────────────────────────────────┐
          │ ROLE_CLIENT_SESSION            │   │ ROLE_HOST_STANDBY              │
          │ FGS Type: SPECIAL_USE          │   │ FGS Type: SPECIAL_USE          │
          │ · 保活远控/PiP/Custom Tabs 隧道 │◄─►│ · 启动被控监听等待连接          │
          │ · 严禁启动被控监听服务          │   │ · 权限按需引导，零强制弹窗      │
          └────────────────────────────────┘   └───────────────┬────────────────┘
                                                               │ MediaProjection 授权成功
                                                               ▼
                                               ┌────────────────────────────────┐
                                               │ ROLE_HOST_CAPTURING            │
                                               │ FGS Type: SPECIAL_USE |        │
                                               │           MEDIA_PROJECTION     │
                                               │ · 采集屏幕 + 硬编推流          │
                                               │ · 通知栏展示「正在被协助·停止」 │
                                               └───────────────┬────────────────┘
                                                               │ 会话断开 / Token 被回收
                                                               ▼
                                               自动降级回 ROLE_HOST_STANDBY（若双角色均清零则 stopSelf）
```

- **前台启动纪律**：所有角色激活均在用户交互的前台上下文完成，严禁在后台或应用退出流程中启动前台服务或静默拉起 Activity（100% 遵守 Android 10–16 BAL 策略）。

---

### 3.2 双向零拷贝视频编解码与统一渲染管线架构

#### A. 控制端：静态叠层 Underlay `SurfaceView` + 统一 GLES 3.0 画布
为做到与 iOS `CAMetalLayer` 同等的零拷贝低延迟与像素级锐利画质，同时消除 Android 双 `SurfaceView` 运行期叠层闪烁，采用**初始化即定型的静态叠层模型**：

1. **视图叠层契约**：
   - `MainActivity` 保持不透明 Window（严禁开启半透明 Window 破坏 PiP 与手势动画）；
   - 在 Flutter 渲染表面 Attach 之前，静态配置 `FlutterSurfaceView` 为 MediaOverlay 透明叠加层（并对已知 Z-Order 异常机型保留回退 `FlutterTextureView` 的安全配置）；
   - 原生视频画布 `VibeAndroidVideoSurfaceView` 位于其正下方，默认处于 **`GONE`** 状态（非远控页零图层开销、零挖洞），触摸事件 100% 穿透给上层 Flutter；仅在远控会话创建原生画布时切换为 `VISIBLE`，离开远控页或销毁表面前同步完成 `glFinish()` 资源回收并立即置回 `GONE`。
2. **单轨硬解零拷贝链路（H.264 / HEVC / AV1）**：
   - 硬件能力探测统一在 Android 原生层经 `MediaCodecList` 完成（过滤全部软件解码器，精确采集硬件解码器名称、`FEATURE_LowLatency` 与 `FEATURE_AdaptivePlayback`）；
   - 统一采用 **`MediaCodec → Surface(SurfaceTexture) → GL_TEXTURE_EXTERNAL_OES`** 单轨零拷贝输出（覆盖 API 28–36，自动完成硬件步长裁剪、纹理变换矩阵与 GPU Fence 同步，彻底避开多轨 `AImageReader`/`AHardwareBuffer` 在碎片化 ROM 上的绿边与驱动泄漏风险）；
   - Rust 侧负责 Annex-B 码流 SPS/PPS/VPS 预解析（提取真实分辨率与 CSD 参数后再初始化解码器，防止低容错 SoC 崩溃），通过复用的零 GC 缓冲投递至独立解码线程，并按芯片厂商策略注入低延迟配置；当硬件解码出现不可恢复错误时自动降级软解并请求关键帧，永不黑屏卡死。
3. **4:4:4 代码清晰零拷贝上传链路（VP9 I444 · 零 UAF 并发模型）**：
   - 编译期强制开启 `libvpx` ARMv8 NEON 汇编优化，并在内存受限设备上为解码线程数设立合理上下限（大核并行策略），保障 2K 60fps 流畅解码；
   - **严格内存所有权契约**：为彻底消除解码器内部帧缓冲在下一帧被覆写引发的跨线程 UAF 与数据竞争，采用 **Triple-Buffered Mailbox Staging（三槽无阻塞信箱）**：
     - 解码线程在帧对象存活作用域内，将 `Y / U / V` 三平面以紧致行拷贝写入 `writer_slot`（同时剥离 stride 填充，兼顾杜绝旧 GPU 驱动 `GL_UNPACK_ROW_LENGTH` 花屏），耗时 < 1 ms；
     - 持极短原子锁交换 `writer_slot ↔ ready_slot`（始终保留最新帧、零队列积压延迟）并附带色彩空间与量化范围元数据，立即唤醒 GL 线程并返回解码线程；
     - GLES 3.0 渲染线程交换出 `ready_slot ↔ reader_slot`，经双 PBO 异步 DMA 上传至 3× `GL_R8` 纹理，跳过 CPU 端 YUV → RGBA 全量转换。
4. **统一 GLSL ES 3.00 后处理管线（1:1 对齐 iOS Metal 着色器）**：
   - 硬解（OES 外部纹理）与 4:4:4 软解（3× `GL_R8` 纹理）共享同一套后处理管线：单全屏三角形绘制、精确 BT.601/BT.709/BT.2020 色彩矩阵、`1:1` 缩放自动切 Point 采样并关闭锐化、非 `1:1` 支持 **9-tap Catmull-Rom Bicubic** / Bilinear 与 **5-tap FidelityFX Light CAS**、支持 Display P3 广色域直通（无广色域屏自动回退 sRGB）；
   - 通过 `Surface.setFrameRate()` 将视频输出帧率与 LTPO 120Hz 屏幕动态对齐，并提供一键回退软件渲染的逃生配置开关。

#### B. 被控端：标准 `EncoderApi` 零拷贝硬件编码架构（老人机 30fps 低发热）
为彻底摆脱 FFmpeg 与每帧 RGBA 拷贝，同时 100% 兼容服务端多订阅者、QoS 码控与背压体系，被控端硬件编码接入标准编码器抽象（`EncoderCfg::AndroidMc`）：

```text
[Android 屏幕]
   │  MediaProjection + VirtualDisplay (API 34+ 严格单例复用)
   ▼
[MediaCodec.createInputSurface()]  (H.264 / HEVC 硬件编码 · COLOR_FormatSurface)
   │  · 缓存 CSD (SPS/PPS/VPS)，每个关键帧缺失 SPS 时强制前置拼接（100% 自包含）
   │  · 静止自动补帧 (KEY_REPEAT_PREVIOUS_FRAME_AFTER)
   ▼  轻量 JNI 推送压缩 NAL + generation 代际号
[Rust 有界帧队列 (Mutex + Condvar, 容量 4, 满丢旧非关键帧保关键帧)]
   ▼  标准 Pull 消费 (EncoderApi)
[VideoService 主循环] ──► QoS 动态码率反馈 (带节流与死区) / IDR 同步请求 / 多订阅者零黑屏分发
```

- **Android 14–16（API 34+）横竖屏旋转复用铁律**：同一个 `MediaProjection` 严禁二次创建 `VirtualDisplay`。当检测到宽或高变化时，按原子顺序执行：① 创建新对齐尺寸的 `MediaCodec` 与新 `InputSurface` → ② 调用已有 `virtualDisplay.resize()` 与 `virtualDisplay.setSurface(newSurface)` → ③ 释放旧编码器与旧表面 → ④ 递增 `generation` 过滤陈旧帧并通知控制端切换显示参数。
- **故障兜底与安全黑帧**：硬件编码器不可用或关闭硬编开关时自动回退软编兜底；系统 `FLAG_SECURE` 受保护页面（支付/密码输入）出现黑帧时保持连接稳定并在界面给出友好解释。

---

### 3.3 跨层通信、桥接契约与配置体系

#### A. 三条跨层通道与职责划分
1. **Flutter ↔ Rust（复用既有 FRB，0 新增导出）**：统一走通用 KV 读写、全局/会话事件流、原生画布句柄注册与既有锁屏指令。
2. **Flutter ↔ Android 原生（`VibeMobileHostChannel`）**：
   - 将移动端原生能力收口为平台中性抽象接口（Android 对称注册 `viberemote/android_host` 与 `viberemote/android_events`），与 iOS 保持一致的契约语义；
   - 原有遗留通道仅保留 Android SAF 文件目录/导入导出与目录同步，避免双通道职责重叠。
3. **Rust ↔ Android 原生（独立 C ABI / 纯标量 JNI）**：
   - 负责原生上下文初始化、零拷贝画布帧投递、被控硬编压缩 NAL 投递、被控端原始标量按键/手势/文本注入、以及后台通知栏审批回调，**完全不依赖 Kotlin 侧 Protobuf 生成物**。

#### B. `VibeMobileHostChannel` 核心能力契约矩阵

| 能力域 | 方法 / 事件契约 | 核心架构约束 |
| :--- | :--- | :--- |
| **系统与外链** | `openAppSettings`、`consumePendingLaunchUrl`、`onOpenUrl`、`shareLocalFile`、`openInAppBrowser` | 支持 `viberemote://activate` 冷热启动；文件分享经私有 `FileProvider` 且严防路径穿越；应用内预览走 Chrome Custom Tabs（支持半屏 Sheet，无 Chrome 机型自动降级系统浏览器或白名单受限 WebView），严格限制仅允许 `https://` 与本机 `http://127.0.0.1:<port>` |
| **画布控制** | `createNativeCanvas`、`updateNativeCanvasLayout`、`setNativeCanvasShaderOptions`、`destroyNativeCanvas` | 控制 Underlay `SurfaceView` 可见性、视口布局矩阵、着色器模式与 120Hz 帧率同步 |
| **唯一剪贴板桥** | `peekClipboard`、`readClipboard`、`writeClipboard`、`clipboardChanged` | 双模统一唯一实现；元数据探测零系统粘贴提示；文本 4 MiB / 图片 12 MiB（PNG 魔数零重编码透传）；写入图片经 `FileProvider` LRU 缓存生成 URI 并打标防回环；窗口重获焦点后延迟一帧执行变化补偿 |
| **外设与输入** | `getInputPeripherals`、`setPointerCapture`、`inputPeripheralsChanged` | 严格过滤虚拟设备与机身按键；外接鼠标支持 `requestPointerCapture()` 真相对位移、隐藏本地光标及全功能按键；外接键盘直出物理扫描码并提供「PC 键盘模式（`Ctrl ↔ ⌘`）」；软键盘显隐完全由 Flutter 焦点控制，严禁使用窗口级 IME 锁定标志 |
| **网络监测** | `networkPathChanged`（`network \| wake`） | 监听系统默认路由网络，组合底层传输类型、接口名、VPN/Tailscale 状态、计费属性与网络句柄生成主路径签名，400ms 防抖且 `network` 优先于 `wake`，同步驱动控制端秒重连与被控端信令重建 |
| **画中画 PiP** | `isPipSupported`、`startPip`、`stopPip`、`setPipAutoStart`、`getPipAutoStart`、`pipStateChanged` | Activity 级原生 PiP（API 31+ 自动无感进入、API 28–30 走离开提示），**强制钳位宽高比至 `[0.4184, 2.39]`**；进入 PiP 隐藏 Flutter Chrome 由主画布直出；在 `onStop` 精准区分手动划关 PiP 并及时回收会话与前台服务角色 |
| **被控协助** | `hostGetStatus`、`hostStartAssist`、`hostStopAssist`、`hostOpenAccessibilitySettings`、`hostOpenAppDetailsForRestrictedSettings`、`hostOpenBatteryOptimizationSettings`、`hostStateChanged` | 按需驱动 `VibeForegroundService` 被控角色、实时上报屏幕共享与无障碍权限状态、支撑受限设置双跳引导与 BAL 合规重授权 |
| **多形态感知** | `postureChanged`（`flat \| halfOpened`, `hingeBounds`） | 接入 Jetpack WindowManager 实时感知折叠屏展开/合盖/悬停铰链区域，保障内外屏切换零断连、悬停分屏与平板自由窗口自适应 |
| **应用内安装** | `verifyAndInstallApk`、`canRequestPackageInstalls`、`openInstallUnknownAppsSettings` | 承接自更新引擎校验后的本地 APK，执行签名证书指纹全等核验后经 `FileProvider` 拉起系统安装器 |

#### C. 跨端远程控制 Android 动作协议契约（零新 FRB、零改 `libs/hbb_common`）

| 远程动作 | 线缆协议机制 | 被控端执行动作 |
| :--- | :--- | :--- |
| **返回 / 主页 / 多任务** | 复用既有移动端指针控制事件协议 | 无障碍全局动作 `BACK` / `HOME` / `RECENTS` |
| **音量 + / 音量 - / 静音 / 电源菜单** | 复用既有控制键协议 | 调节 **`STREAM_MUSIC` 媒体音量**（而非系统提示音）/ 唤出 `POWER_DIALOG` |
| **锁屏** | 复用项目自有协议 `ControlKey::LockScreen` + 既有锁屏调用通道 | 在按键按下分支且输入法提交前拦截执行 `GLOBAL_ACTION_LOCK_SCREEN` |
| **下拉通知栏** | 在项目自有 `libs/base/protos/message.proto` 增量扩展向后兼容枚举 `ControlKey::OpenNotifications`，控制端通过既有通用会话指令通道触发 | 在按键按下分支且输入法提交前拦截执行 `GLOBAL_ACTION_NOTIFICATIONS` |

#### D. Android 专属本地配置键（`libs/base/src/config/keys.rs`）

| 配置键 | 默认值 | 架构作用 |
| :--- | :--- | :--- |
| `vibe-android-native-gl-canvas` | `"Y"` | 控制端零拷贝硬解/I444 + GLES 3.0 画布总开关（关闭则无缝回退软件渲染） |
| `vibe-android-pointer-capture` | `"Y"` | 外接鼠标时启用 `requestPointerCapture()` 原始相对鼠标模式 |
| `vibe-android-pc-keyboard-swap` | `"N"` | 通用蓝牙/PC 外接键盘 `Ctrl ↔ ⌘` 映射互换开关 |
| `vibe-android-host-hw-encode` | `"Y"` | 被控端 `MediaCodec InputSurface` 零拷贝硬编总开关（关闭则回退软编） |

---

### 3.4 网络穿透、音频与设备身份架构

1. **Android 11+ P2P 与 Tailscale 适配**：
   - 规避 Android 11+ SELinux 对 `RTM_GETLINK` Netlink 的限制，网卡与地址枚举统一采用基于 `RTM_GETADDR` 的安全隔离实现（使用独立私有符号避免与系统 API 24+ libc 同名函数冲突），完整识别 `wlan*` / `rmnet*` / `ccmni*` / `tun*` 等 Android 网卡前缀；
   - Tailscale 复用纳入与 iOS 对称的沙盒网卡探测模式，同时匹配 `tun*` 虚拟网卡并支持被控端监听启动；
   - 系统网络切换事件同时驱动控制端 P2P 热升级与被控端信令/中继通道即时重建。
2. **低延迟音频与断流自愈**：
   - 音频播放走 `cpal → oboe → AAudio` 低延迟通道，并完整接入流断开自动重建恢复机制（带退避重试），确保有线耳机插拔、蓝牙切换与来电中断后音频自动恢复无静音残留。
3. **冷启动保护与设备身份统一**：
   - 移动端跳过桌面级重负载软件编解码冷启动探针，防止中低端机冷启动卡顿；
   - 跨客户端与服务端统一识别 Android 真实设备型号、`Android` 平台标签与 `mobile` 形态图标，确保多端设备列表展示一致。

---

### 3.5 多形态交互架构与远程协助（被控端）信息架构

#### A. 统一 3-Tab 工作台与按需适老化远程协助
Android 与 iOS 共享完全一致的 `VibeGlass` 3-Tab 信息架构（**`我的设备` | `远程协助` | `我的`**）：
- **「我的设备」**：展示同账号下全部 Mac、iOS 与 Android 设备（老人手机作为标准移动设备卡呈现，点击即连）。
- **「远程协助」**：上半区与 iOS 一致支持输入 ID 连接他人；下半区提供 Android 专属的 **「让家人帮我（允许本机被控）」** 适老化大卡片：
  - **未开启态**：一键开启主按钮 + 一句话白话说明，**零权限打扰**；
  - **就绪态**：大号等宽本机设备码 + 6 位临时协助码 + 一键复制/刷新；若已登录同账号则高亮显示「同账号免密直连已就绪」；
  - **协助中态**：醒目展示协助方名称、时长与全宽红色「立即断开」按钮，确保老人拥有绝对掌控权；
  - **极简 2 步权限体检（零连环阻断弹窗）**：
    1. **允许看到屏幕**：屏幕共享 + 通知权限（拉起前 1 秒提示选择「整个屏幕」；若系统回收授权，上报明确等待态并通过高优通知由用户点按合规恢复）；
    2. **允许帮我点击屏幕**：无障碍服务——内置适配 Android 14/15 行为的**正确顺序双跳引导**：① 先前往无障碍页尝试开启（触发一次系统受限提示，使系统解锁应用详情页右上角入口）→ ② 仅当受限时打开本应用详情页点右上角 `⋮` 允许受限设置 → ③ 返回点亮开关。
- **双帮扶模式与后台合规审批**：
  - **同账号家人**：免密一键直连 + `vibe_p2p` 全链路打洞，零弹窗接管；
  - **临时协助亲友**：前台弹出 `VibeGlass` 适老化大字确认卡（「允许协助 / 拒绝」）；后台通过高优通知栏快捷操作按钮实现 BAL 合规一键审批（授权有效时直接后台建流，授权失效时由用户点击通知一步完成重授权并接通）。

#### B. 跨端反连 Android 被控手机体验闭环
当 **macOS / iOS / Android 控制端** 连接至一台 Android 被控手机时，UI 自动切换为手机帮扶语义：
- **移动控制端（iOS & Android）**：
  - 会话态默认覆盖为「直接触控」模式（指哪打哪，不覆写用户对 Mac 的触控板偏好）；
  - 底部快捷栏切换为 5 槽 Android 导航栏（**`返回` | `主页` | `多任务` | `键盘` | `操作`**，针对 360dp 窄屏保障触控热区不溢出）；操作抽屉首屏直出 `音量+` / `音量-` / `下拉通知栏` / `电源` / `锁屏`，隐藏 Mac 专属虚拟屏/隐私黑屏等项。
- **macOS 控制端**：
  - 展示底部居中的 `VibeGlass` 暗房悬浮手机控制坞（返回 / 主页 / 多任务 / 媒体音量 / 下拉通知栏 / 电源 / 锁屏），并与控制中心显隐联动、放开 Android 锁屏动作；
  - 针对 9:20 竖屏与 20:9 横屏旋转，在视口变更与帧尺寸变化时自动重算居中偏移、防异步帧拉伸并同步更新小窗比例。

#### C. Android 手机、折叠屏与平板专项适配
- **全面屏手势防误触**：远控全屏启用沉浸模式，将系统每侧 200dp 手势排除区动态分配给高频边缘交互带，并拦截预测性返回防止侧滑误断远程会话。
- **折叠屏悬停模式（Tabletop Mode）**：内外屏切换保持会话与 GL 上下文零中断；水平半折悬停时自动呈现「上半屏远程桌面 + 下半屏虚拟编程键盘/精密触控板」。
- **平板多窗与桌面模式**：支持分屏、自由多窗与 Samsung DeX，接入磁吸/蓝牙键鼠自动收起冗余触控浮层，支持手写笔悬停预览光标与侧键右键。

---

### 3.6 构建隔离、防抹除发布与混合五重安全自更新架构

#### A. 构建依赖隔离与零入库签名分层
- **物理隔离的 `vcpkg` 工具链**：Android 原生多媒体依赖（`libvpx` 强制启用 ARMv8 NEON、`aom`、`libyuv`、`opus`、`cpu-features`，零 FFmpeg）安装至独立目录并软链挂载，与 `arm64-osx` / `arm64-ios` 零共享写冲突；构建预检脚本强制校验 NEON 符号存在与本机依赖就绪。
- **包名与签名解耦**：内部 `namespace` 与 JNI 桥接包严格固定，对外 `applicationId` 默认为公开开发值 `dev.viberemote.android.local`，所有 `FileProvider` 与系统意图动态读取运行时包名；生产包名与 Release Keystore（`deploy/secrets/viberemote-release.jks`）通过未入库的 `0600` 权限凭据文件在发布期注入。

#### B. 官网多端版本契约与防互相抹除发布模型
- **向后兼容 `releases/latest.json`（V1.2）**：保留顶层 macOS 字段 100% 不变，新增可选 `"android"` 子对象（含 `version`、`buildNumber`、`filename`、`url`、`sizeBytes`、`sizeLabel`、`sha256`、`minAndroidSdk`、`minAndroid`、`publishedAt`、中英文 `releaseNotes`/`releaseNotesEn`）。
- **原子 Read-Modify-Write 发布与独立回滚**：发布脚本支持单发 macOS、单发 Android、双端同发及按 `--platform macos|android` 独立回滚；写入 `latest.json` 前强制拉取线上现网清单做字段级合并（fail-closed），从机制上彻底杜绝单端发布或回滚抹除另一端线上版本。
- **服务端多端捎带与官网校验**：API 保留旧版单字段兼容老 macOS，增量追加按平台分流的 `latest_releases`；前端下载站按 `.dmg` 与 `.apk` 严格隔离 URL 安全校验，并为 Android 浏览器直达下载与微信内浏览器提供引导。

#### C. Rust + Kotlin 混合五重安全自动更新架构（0 新增 FRB）

```text
[Rust 更新核心 (vibe_updater 跨 macOS/Android 复用)]
  防线 1: 编译期注入官网源地址 + TLS 1.2+ 严格同源防重定向劫持 + 显式 Referer 护栏
  防线 2: SemVer + buildNumber 防降级校验 + minAndroidSdk 兼容性校验
  防线 3: 流式有界下载 (sizeBytes + 1 字节上限 + O_NOFOLLOW + 0700 私有缓存目录)
  防线 4: 全量 SHA-256 摘要校验 → 推送统一更新状态事件至 Flutter
          │
          ▼  (校验通过的本地 APK 路径)
[Kotlin 原生安装校验器 (VibeAndroidUpdater)]
  防线 5: 解析候选 APK 签名证书，拒绝多签混充，校验 packageName 与证书 SHA-256 指纹
          与当前已安装自身包严格全等（Debug 包自然拦截覆盖 Release 包）
          → 检查未知来源安装权限 → 通过 FileProvider 授权 URI 拉起系统安装器
```

---

## 4. 验收基线（Acceptance Baseline）

1. **工程与质量门禁全绿**：
   - Android 预检（含 NEON 符号校验、依赖隔离校验、防泄密校验）与 `arm64-v8a` Release 构建全绿；
   - Rust 全量单测、Flutter 静态分析与全量单测（含双静态守卫与 Android 反向文案守卫）、服务端 API 单测、官网前端校验全绿；
   - macOS `L1`/`L2` 防劣化跑分门禁严格返回 **`exit 0`（`ALL GATES PASS`）**。
2. **控制端 1:1 对标验收**：登录与通行码拉起、全场景 P2P（含 Android 11+ LAN/IPv6/Tailscale `tun0`）+ WSS 切网秒重连、H.264/HEVC 单轨硬解零拷贝 + VP9 I444 3-Slot Mailbox GPU 直出 + Catmull-Rom/CAS/P3、无锁死软键盘弹窗、外接键鼠 `PointerCapture`、唯一图文剪贴板、PiP（自动进入/比例钳位/划关回收）、Custom Tabs 预览、SAF 文件传输、终端与音频断流自愈全通。
3. **被控端与跨端互控验收**：默认零权限打扰；开启协助 2 步极简引导（含 Android 14/15 正确双跳受限设置）；零拷贝硬编 30fps 低发热且旋转不断流；BAL 合规通知栏后台审批与授权回收自愈；macOS / iOS / Android 控制端连入 Android 手机完整操控返回/主页/多任务/媒体音量/下拉通知栏/电源/锁屏与竖横屏自适应。
4. **发布与自更新验收**：多端独立发布/回滚零互相抹除；混合五重安全自更新端到端通过；Release APK 签名校验通过，具备随时签发首版正式包条件。

---

## 5. 显式非目标（Explicit Non-Goals）

- ❌ **不做 Windows / Linux 端适配**，不做 `armv7` / `x86_64` ABI 构建，不做 iOS 被控端。
- ❌ **不做语音通话**（不包含麦克风通话前台服务与语音通话 UI）、不做开机静默后台自启。
- ❌ **不做 144Hz 游戏串流、手柄/摇杆映射、远程打印、摄像头、白板涂鸦**。
- ❌ **Phase 1 不上架 Google Play**（不接入 Play Billing / Play Integrity / FCM 推送，仅保留构建变体扩展点）。
- ❌ **不引入跨 Mac 软件 KVM 与跨 Mac 联动作息本地能力**。

---

## 6. 分阶段交付路线图

> 具体任务边界、依赖 DAG 与可执行验证项以 [`docs/outline.json`](../../outline.json) 为唯一真相源，全部开发与门禁验收通过后统一签发首版正式 APK：

```text
AND-1（工具链隔离与 NEON 基建 / 插件现代化 / 标量 JNI 去 Protobuf / 干净工程骨架）
  │
  ▼
AND-2（Rust 双模运行时加固 / 单一 VibeForegroundService / 最小 HostChannel / 统一 3-Tab MVP）
  ├──────────────────────────────┬──────────────────────────────┐
  ▼                              ▼                              ▼
AND-3（控制端原生 5 件套 /      AND-5A（被控端零拷贝硬编 /     AND-5B（macOS / iOS / Android
 多形态适配 / 文件终端外设 /     API 34+ 旋转复用 / BAL 审批 /  三端反连 Android 手机导航坞
 双语平台化与反向文案守卫）       适老化协助 UI 与双跳引导）     与竖横屏旋转自适应闭环）
  │                              │                              │
  ▼                              │                              │
AND-4（控制端单轨零拷贝硬解 /     │                              │
 VP9 I444 三槽信箱 GPU 直出 /    │                              │
 统一 GLES 3.0 着色器画布）       │                              │
  └──────────────┬───────────────┴──────────────────────────────┘
                 ▼
               AND-6（多端 latest.json V1.2 / Read-Modify-Write 防抹除发布 /
                      Rust+Kotlin 混合五重自更新 / 官网下载站 / 首版发包验收）
```

---

## 7. 架构决策账本（Decision Ledger）

| 编号 | 决策主题 | 锁定架构结论 | 核心权衡依据 |
| :---: | :--- | :--- | :--- |
| **D1** | 平台与产品边界 | **macOS（主控/被控）+ iOS（纯控制端）+ Android 9+ `arm64-v8a`（控制端 + 按需被控端）** | 兼顾 Vibe Coding 移动控制端 1:1 统一与家庭远程帮扶老人手机刚需 |
| **D2** | 前台服务架构 | **单一状态机 `VibeForegroundService`（`specialUse \| mediaProjection`）**，按需激活、默认零权限打扰 | 彻底规避 Android 14–16 FGS 类型超时/权限异常与双通知生命周期冲突 |
| **D3** | 双向零拷贝视频（零 FFmpeg） | 控制端：**`MediaCodec → SurfaceTexture` 单轨硬解 + `libvpx` NEON I444 3-Slot Mailbox → GLES 3.0**；被控端：**`EncoderCfg::AndroidMc`（`MediaCodec InputSurface` + API 34+ 复用 `VirtualDisplay` + 关键帧自包含 CSD）** | 全栈零 FFmpeg 省 15–20 MB 包体；单轨杜绝驱动碎片化与 I444 跨线程 UAF；被控端满足标准码控/多订阅者并保障中低端机低发热 |
| **D4** | 跨层接口与零 Protobuf JNI | 严守**零新增 FRB**与**零改 `libs/hbb_common`**；Android JNI 边界传递轻量原始标量/字节，移除 Kotlin 侧 Protobuf 与重复剪贴板通道 | 消除冗余双次编解码与构建链耦合，实现双模唯一剪贴板与统一安全边界 |
| **D5** | 跨端反连 Android 协议 | 复用既有锁屏枚举，并在自有 `libs/base/protos/message.proto` 增量定义 `OpenNotifications`；控制端通过既有通用会话通道触发 | 零侵入上游子模块、零新增 FRB，完整打通三端操控老人手机 |
| **D6** | 跨端 UI 兼容与输入模型 | 保留既有移动端核心文件命名与测试基线，增量扩展 Android 专属模块；完全交由 Flutter 焦点控制软键盘显隐，废弃窗口级 IME 锁定 | 保障 iOS/macOS 零回归，根治远控弹窗软键盘锁死问题 |
| **D7** | 交付与安全分发策略 | **全量开发验收完毕后统一签发首版正式 APK**；官网私有 OSS/CDN 直链 + **Read-Modify-Write 防抹除发布** + **Rust/Kotlin 混合五重安全自更新** | 零审核分钟级迭代，天然支持无障碍/录屏协助能力，杜绝双端发版互覆盖 |
