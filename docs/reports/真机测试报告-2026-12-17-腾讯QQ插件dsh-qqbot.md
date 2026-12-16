# 真机测试报告 —— 腾讯官方 QQ 插件 `@tencent-connect/dsh-qqbot@0.5.6` 在 dsh-android 上能不能正常用

> 测试日期：2026-12-17（凌晨 02:25–02:55）
> 类型：真机兼容性测试（只读为主 + 一次已授权的插件安装）
> 施工目录：`G:\code\dsh-android`
> 设备：Xiaomi M2102J2SC（序列号 `49aa****`）
> 结论一句话：**能装上、能加载、能走到扫码绑定并跑通一条 QQ 图片消息的端到端回合**；但「包名在线安装」被 App 内置 pnpm 包装脚本的 `view` 透传失效卡住（`pnpm view ... EACCES`），改走本地 tarball 安装成功。

---

## 2.1 结果矩阵（放最前）

| 编号 | 测试项 | 结果 | 设备侧证据指针 | 备注 |
|---|---|---|---|---|
| S0-1 | 设备识别与基线快照（9 文件） | 通过 | `evidence-2026-12-17/device/env.txt`；`device/baseline/*.txt` | 1 台设备在线；APK 1.21.10 / versionCode 66；非 root；已装 Shizuku |
| S0-2 | 日志基线 | 通过 | `logs/dsh-web.before.txt` | 15 行 / 1300 B；开工时 App 引擎未启动 |
| S1-1 | 打开 App 进 dsh Web UI | 通过 | `raw/screenshots/step1_launch.png`、`step1_webui.png` | `monkey` 拉起；引擎自动启动；出现本地 token URL（已脱敏，不抄原文） |
| S1-2 | 找到 dsh Web UI 的 Plugins / 插件 入口 | 通过 | `raw/screenshots/step1_sidebar.png`；`raw/ui/step1_sidebar2.xml` | 侧栏「插件」入口存在 |
| S2-1 | 包名安装（中国大陆镜像源） | **失败** | `ui/step2_install_query_error.txt`；`raw/screenshots/step2_pnpm_eacces.png` | 查询插件元信息阶段 `pnpm view` 报 `spawn view EACCES` |
| S2-2 | 包名安装（npm 官方源） | **失败** | `ui/step2_install_query_error.txt`；`raw/ui/step2_official_attempt.xml` | 与 S2-1 同一错误 |
| S2b-1 | 本地 tarball 安装（备选路径） | 通过 | `raw/ui/step2b_install_details.xml`；`raw/screenshots/step2b_install_details.png` | `$ pnpm add /sdcard/Download/tencent-connect-dsh-qqbot-0.5.6.tgz` → `Packages: +37`，`Done in 7.9s` |
| S3-1 | 启用插件 + 加载检查 | 通过 | `logs/dsh-web.after.txt`；`raw/ui/step3_after_enable.xml`；`raw/screenshots/step3_after_enable.png` | 侧栏出现「QQ 机器人」；日志出现二维码与绑定链接；无 import/activate 报错 |
| S4-1 | 无凭据路径：扫码绑定流程 | 通过 | `logs/dsh-web.after.txt`；`raw/dsh-web.after-raw-lines16-43.txt` | 出现 ASCII 二维码 + `connect.html?task_id=...`（task_id 已脱敏） |
| S4-2 | 主人扫码绑定 | 通过 | `logs/dsh-web.after.txt`；`ui/step4_qqbot_page_notes.txt`；`raw/screenshots/step4_qqbot_page_bound.png` | `✔ 扫码绑定成功!` → `[im-qqbot] Bot ready!`；设置页显示「已绑定 / 在线 / 54ms」 |
| S4b-1 | 主人发 QQ 图片消息 → 会话/模型回复 | 通过 | `ui/step4b_qq_session_notes.txt`；`raw/screenshots/step4b_relaunched.png`；`raw/ui/step4b_trajectory.xml` | 新会话生成；模型回复落在 DSH 会话；图片消息以 `Image: <QQ URL>` + `[图片]` 进入 user message |
| S4b-2 | QQ 客户端侧是否收到回复 | 未测 | — | 设备侧只能看到 DSH 会话内的模型回复；QQ 收件需主人确认 |
| S5-1 | 插件数据目录/文件系统兼容性 | 通过（部分） | `ui/step4b_qq_session_notes.txt`；`logs/dsh-web.after.txt` | 插件 HOME=`~/.dsh-qqbot`（落点 `/data/user/0/com.deepseek.harness/files/.dsh-qqbot/`，adb 不可读）；无相关 EACCES/ENOENT 日志 |
| S6-1 | 失败定位（`pnpm view EACCES`） | 已定位 | 本报告 §S6；`ui/step2_install_query_error.txt` | 归因：App 内置 `bin/pnpm` 包装脚本导致 pnpm `view` 透传 npm 分支失效（宿主侧，非插件问题） |
| S7-1 | 带凭据的端到端（条件分支） | 不适用 | — | 凭据来自主人扫码，并入 S4b |
| S8-1 | 收工复检 + after 快照 + diff | 通过（含漂移声明） | `device/after/*.txt`；`device/after/diff-system.txt`；`device/after/key_settings_after.txt` | 3 项 system + 3 项 global 漂移，非测试命令所致，主人确认保持现状不动 |

---

## 2.2 逐项记录

### S0 · 设备识别 + 基线（只读）

- 现象：`adb devices -l` 仅 1 台设备在线（`49aa****`，model M2102J2SC）；APK `com.deepseek.harness` versionName 1.21.10 / versionCode 66；数据目录 `/sdcard/DeepSeekHarness/`；开工时 App 未在前台、引擎未启动，`dsh-web.log` 为 15 行 / 1300 B。
- 证据：`device/env.txt`；`device/baseline/{global,system,secure,power,audio,doze_whitelist,packages,getprop,pkg_dsh}.txt`；`logs/dsh-web.before.txt`。
- 判断：通过。9 文件基线齐全。

### S1 · 打开 App 进 dsh Web UI（只读）

- 现象：`monkey -p com.deepseek.harness -c android.intent.category.LAUNCHER 1` 拉起 App；App 自动解包并拉起内置 node 引擎；`dsh-web.log` 出现本地 `http://127.0.0.1:3080/?token=<已脱敏>`（仅确认出现，不抄原文）。Web UI 侧栏可见「插件」入口。
- 证据：`raw/screenshots/step1_launch.png`、`step1_webui.png`、`step1_sidebar.png`；`raw/ui/step1_sidebar2.xml`。
- 判断：通过。未改动任何设置。

### S2 · 安装 `@tencent-connect/dsh-qqbot@0.5.6`（核心动作）

#### S2-1 / S2-2 包名在线安装（失败，两条源同样报错）

- 现象：Plugins → 「添加插件」→ 输入 `@tencent-connect/dsh-qqbot@0.5.6` → 界面报错（镜像源、官方源各试一次）。原文：

```
无法获取插件信息：undefined  ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL  Command failed with EACCES: view @tencent-connect/dsh-qqbot@0.5.6 name version description dsh --json --registry=https://registry.npmmirror.com/ --config.fetch-retries=0 spawn view EACCES
```

官方源（`registry.npmjs.org`）报同一错误，仅少 `--registry=...` 段：

```
无法获取插件信息：undefined  ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL  Command failed with EACCES: view @tencent-connect/dsh-qqbot@0.5.6 name version description dsh --json --config.fetch-retries=0 spawn view EACCES
```

- 证据：`ui/step2_install_query_error.txt`；`raw/screenshots/step2_pnpm_eacces.png`；`raw/ui/step2_source_dropdown.xml`；`raw/ui/step2_official_attempt.xml`。
- 判断：**失败**。触发阶段：**安装（元信息查询 / preflight）**，发生在 `dsh-plugin-manager` 的 `viewProfilePackage` 调用 `pnpm view ...` 时（尚未下载包、与插件内容无关）。初步归因见 §S6（**宿主内置 pnpm wrapper 的路径问题，不是 Node 版本、缺包、网络或插件 peer 兼容**）。未出现 `Allow these scripts and retry` 构建脚本审批弹窗。

#### S2b-1 本地 tarball 安装（成功）

- 现象：按备选路径把 `tencent-connect-dsh-qqbot-0.5.6.tgz` 推至 `/sdcard/Download/`（sha256 与本地一致：`baed1e63…`）；在 Add plugin 填入 `/sdcard/Download/tencent-connect-dsh-qqbot-0.5.6.tgz` → 安装详情显示：

```
$ pnpm add /sdcard/Download/tencent-connect-dsh-qqbot-0.5.6.tgz
Packages: +37
Progress: resolved 37, reused 0, downloaded 37, added 37, done
Done in 7.9s using pnpm v10.18.3
安装位置：/data/user/0/com.deepseek.harness/files/payload/dshhome/profiles/web
```

- 证据：`raw/ui/step2b_install_details.xml`；`raw/screenshots/step2b_install_details.png`；`raw/screenshots/step2b_install_wait1.png`。
- 判断：通过。本地 tarball 路径不经过 `pnpm view`，所以绕开了 S2 的宿主 bug；无构建脚本审批。

### S3 · 启用/重启 + 加载检查

- 现象：点「立即启用」后，Web UI 侧栏立即出现「QQ 机器人」入口；Plugins 页出现「已安装 1 → QQ 机器人 (dsh-qqbot)」；`dsh-web.log` 从 15 行增至 43 行（新增 ASCII 二维码 22 行 + 两行提示 + 一行链接 + 空行，含 `connect.html?task_id=...`，task_id 已脱敏）。`logcat -s DeepSeekHarness` 同步镜像到这些 node 行。**未**出现 `failed to import` / `entry did not activate` / `did not activate` / `Cannot find module` / `ENOENT` 等错误；Web UI 正常，无白屏/卡死。
- 证据：`logs/dsh-web.after.txt`；`logs/logcat-excerpt.txt`；`raw/ui/step3_after_enable.xml`；`raw/screenshots/step3_after_enable.png`；`ui/step3_plugin_loaded_notes.txt`。
- 判断：通过。插件加载成功；宿主未被拖垮。备注：`dsh-web.log` 是引擎 node stdout/stderr 镜像，只抓到 `console.log` 级输出，Cordis `logger.info`（如「凭据未配置，启动扫码绑定...」）没有出现在该文件里；以二维码/链接与后续 `Bot ready` 为判据。

### S4 · 无凭据路径：扫码绑定

- 现象：启用后数秒内日志出现 ASCII 二维码（`▄/█/▀` 成片）与提示：
  - `请使用手机 QQ 扫描上方二维码，完成机器人绑定。`
  - `二维码显示异常？点击下方链接，用浏览器打开即可完成扫码:`
  - `https://q.qq.com/qqbot/openclaw/connect.html?task_id=<已脱敏>&source=dsh-qqbot&_wv=2`
  链路/链接原样交回主人，由主人用手机 QQ 扫码（ZCode 未自己打开、未登录 QQ 开放平台、未填凭据）。
- 证据：`raw/dsh-web.after-raw-lines16-43.txt`（原始含 task_id，仅本地 raw）；`logs/dsh-web.after.txt`（脱敏）；`raw/screenshots/step4_sidebar_qqbot.png`。
- 判断：通过。插件在手机 dsh 里能加载并走到无凭据扫码绑定流程；未发现访问 q.qq.com 的网络/TLS 报错。

- 主人扫码后：日志出现（已脱敏）：

```
✔ 扫码绑定成功! AppID: 1906****
[im-qqbot] Bot ready! appId=1906****
```

  Web UI「设置 → QQ 机器人」页显示：`v0.5.6`、`已绑定`、`在线`、`54ms`、AppID `1906****`、私聊白名单 1 人（扫码用户，OpenID 已脱敏），服务范围「私聊 - 白名单」。
- 证据：`logs/dsh-web.after.txt`；`ui/step4_qqbot_page_notes.txt`；`raw/screenshots/step4_qqbot_page_bound.png`；`raw/ui/step4_after_scan_now.xml`。
- 判断：通过。插件自行把凭据写入 profile（`cordis.patch.yml`，App 私有目录不可读，从成功绑定/在线状态间接确认）并完成热重载，网关已连上 QQ 平台。

### S4b · 主人发了一张 QQ 图片消息后的端到端观察

- 现象：主人从 QQ 私聊发送一张图片（未发文字）后：
  - DSH Web UI 出现新会话，标题 `Process uploaded image with AI assistant`；
  - 轨迹页显示第 1 轮 user message 内容是：
    `Image: https://multimedia.nt.qq.com.cn/download?appid=1406&fileid=<已脱敏>&rkey=<已脱敏>&spec=0` + 空行 + `[图片]`
  - 模型用 `bash` 自行 `curl` 下载该图片到 `/data/user/0/com.deepseek.harness/files/payload/dshhome/tmp/qqimg.jpg`（24,413 字节，JPEG），随后通过 `read_image` 查看并给出回复：
    `哈哈哈，这只鹿喊得也太急了——「快给我妈发红包啊！！爸！！！」😂 这图是要我帮你提醒谁吗，还是纯分享给我乐一乐？`
  - 会话页显示「已完成，用时 10 秒」，1 轮 4 步。
- 证据：`ui/step4b_qq_session_notes.txt`；`raw/screenshots/step4b_relaunched.png`；`raw/screenshots/step4b_trajectory.png`；`raw/ui/step4b_trajectory.xml`；`raw/ui/tool_row_expand.xml`。
- 判断：**入站消息 → 插件 → DSH 会话 → 模型回复**链路通过。备注：
  - 插件 `attachmentProcessor` 的媒体预下载未把本地路径注入 user message（消息里是远程 URL，不是 `/.../media/...` 本地路径），所以模型自行用 bash 下载成功；由于 App 私有目录不可读且日志只镜像 stdout，无法从设备侧读到 `im-qqbot: download failed` 等级别的细节，**无法归因**是下载超时/SSRF 检查/其他原因（不猜）。
  - 模型回复已出现在 DSH 会话中；**QQ 客户端侧是否实际收到这条回复，设备侧无法验证（未测）**，需要主人看 QQ 确认。

**关于「腾讯有没有塞东西」的检查（源码 + 运行观测）**：

- 插件注入 system prompt 的内容：只有 `你正在 QQ 聊天中与用户对话。`（来自 `lib/prompt/rules.js` 的 `RULES_TEXT`，在轨迹「初始系统提示词」中可见）。`persona` / `extra` / `turn-meta` / `background` 均未出现（对应 `session-manager.js` 里 personaCard/turnContext 当前恒空的注释）。
- 插件向会话注入的 user message：只有 QQ 消息本身的附件标签与 QQ 多媒体 URL（`Image: https://multimedia.nt.qq.com.cn/...` + `[图片]`），无额外隐藏文本。
- 插件新增注册的工具：`qqbot_send_file`（出现在该会话工具列表）。未发现其他 QQ 相关工具或隐藏系统提示。
- 插件包内外部 URL（`grep -rhoE 'https?://...' lib/`）：仅 `https://api.bot.qq.com`（QQ Bot API）。SDK 依赖内出现的 `api.sgroup.qq.com` / `bots.qq.com` 被插件 `baseUrl/tokenBaseUrl` 覆盖为 `api.bot.qq.com`；`q.qq.com` 仅用于扫码绑定阶段。未发现 telemetry / analytics / 上报类端点或代码。
- 运行期网络（`/proc/net/tcp`，uid 10264 = com.deepseek.harness）：观测到到 `43.159.235.46:443` 的 ESTABLISHED 连接（QQ 平台方向），另有 `172.217.114.4:443`（Google IP，未深究，疑系统/WebView 相关）；其余为本机回环（3080 等）。未见其他境外未知外联。

### S5 · 插件数据目录/文件系统兼容性

- 现象：插件 `PLUGIN_HOME` 默认 `~/.dsh-qqbot`；会话 system prompt 中显示 `Your working directory is /data/user/0/com.deepseek.harness/files/.dsh-qqbot/workspace.`，说明插件工作目录已在 App 私有目录下创建并可用。`dsh-web.log` 未出现 EACCES/ENOENT 等文件系统报错。
- 证据：`ui/step4b_qq_session_notes.txt`（system prompt 节选）；`logs/dsh-web.after.txt`。
- 判断：通过（**私有目录 adb 不可读，未验证文件内容**）。仅确认路径与无报错。

### S6 · 失败定位：包名在线安装的 `pnpm view EACCES`

- 现象：见 S2-1 / S2-2 原文。
- 证据：`ui/step2_install_query_error.txt`；`raw/screenshots/step2_pnpm_eacces.png`。
- 阶段：**安装（preflight 元信息查询）**。
- 初步归因（已读本地同源文件 + APK 内 payload 对照，文件 SHA 一致）：
  1. `dsh-plugin-manager` 的 `viewProfilePackage()` 用 `execa(options.command ?? "pnpm", ["...","view", spec, "name","version","description","dsh","--json",...])` 查询插件元信息。
  2. App 内置的 `payload/bin/pnpm` 包装脚本（`woaiys3-app/android-app/build.sh:298-314` 生成；APK `assets/payload.zip` 内一致）执行：
     `exec "$NODE" "$DIR/../pnpm/bin/pnpm.cjs" --config.package-import-method=copy "$@"`
     即把 `--config.package-import-method=copy` 放在参数最前面。
  3. 内置 `pnpm` dist 入口（`devhome/payload/pnpm/dist/pnpm.cjs:200340` 附近）用 `switch (argv[0])` 判断是否为 `view` 等「透传给 npm」的命令；由于 `argv[0]` 变成了 `--config.package-import-method=copy`，`view` 分支未命中，落入默认 `runPnpm()`。
  4. pnpm 将 `view` 当作未知命令/脚本再 fallback 到 `exec view ...`，于是 `spawn view EACCES`（`ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL`）。
- 结论：**归因明确——宿主（dsh-android 侧）内置 pnpm 包装层的参数前置导致 pnpm 透传 npm 的入口判断失效**；不是插件不兼容、不是 Node 版本问题、不是 registry 网络问题（两个源同错，且 tarball 安装走 `pnpm add` 成功）。按任务书未改任何源码/APK。

### S7 · 带凭据的端到端（条件分支）

- 判断：不适用。凭据由主人扫码获得，端到端已在 S4b 合并观察；无另外提供的 AppID/AppSecret。

---

## 2.3 环境档案

| 项 | 值 |
|---|---|
| 型号 | M2102J2SC |
| 厂商 | Xiaomi |
| Android 版本 / SDK | 13 / 33 |
| ABI | arm64-v8a |
| WebView 版本 | 159.0.8154.58 |
| APK versionName / versionCode | 1.21.10 / 66（minSdk 24, targetSdk 28） |
| 设备序列号（公开打码） | `49aa****` |
| 是否 root | 否（`adb shell id` = uid=2000(shell)，无 `su`，`ro.debuggable=0`） |
| 是否 Shizuku | 已安装 `moe.shizuku.privileged.api`；本测试未使用、未改动 |
| MIUI 版本 | V140 |
| build display id | TKQ1.220829.002 test-keys |
| 引擎 / Node | 内嵌 dsh 0.2.0-rc.2 + 内置 Node（引擎进程为 app 子进程 `node`） |
| 数据目录 | `/sdcard/DeepSeekHarness`（日志 `dsh-web.log`） |

完整信息：`evidence-2026-12-17/device/env.txt`、`device/baseline/getprop.txt`、`device/baseline/pkg_dsh.txt`。

---

## 2.4 设备状态变更表

| 键/项 | 原值 | 新值 | 是否已还原 |
|---|---|---|---|
| dsh profile 插件 `@tencent-connect/dsh-qqbot@0.5.6` | 未安装 | 已安装并启用（含 37 个依赖包） | 否（任务授权保留） |
| 插件凭据（profile `cordis.patch.yml` 的 appId/appSecret + 扫码用户私聊白名单） | 无 | 主人扫码后由插件自行写入 | 否（任务授权范围内） |
| 插件数据目录 App 私有 `.../files/.dsh-qqbot/`（workspace 等） | 无 | 插件运行时创建 | 否（插件运行产物） |
| 临时文件 `/sdcard/Download/tencent-connect-dsh-qqbot-0.5.6.tgz` | 无 | 已推送用于 tarball 安装 | 是（已删除） |
| 临时文件 `/sdcard/_dsh_ui.xml` | 无 | 多次 uiautomator dump | 是（每次取完即删，收尾核查不存在） |
| `system accelerometer_rotation` | 0 | 1 | 否（非本测试命令所致；**主人确认保持现状**） |
| `system screen_brightness` | 62 | 70 | 否（同上；另 `screen_brightness_mode=1` 自动亮度开启，系统可自行调整） |
| `system display_color_mode` | 271 | 258 | 否（同上） |
| `global ble_scan_low_power_interval_ms` | 3000 | 660 | 否（系统/其他原因，非本测试命令） |
| `global ble_scan_low_power_window_ms` | 200 | 66 | 否（同上） |
| `global fast_connect_ble_scan_mode` | 2 | 1 | 否（同上） |
| `global stay_on_while_plugged_in` | 0 | 0 | 未变（✅） |
| `secure *` / `packages` | — | 无差异 | — |

**本测试对系统设置的写入：0 次**（未执行任何 `settings put`、`wm`、`svc` 持久化命令；唤醒屏幕只用 `input keyevent KEYCODE_WAKEUP`，另有 `wm dismiss-keyguard` 当次解锁）。

**收尾关键三键 `settings get` 输出**（来自 `device/after/key_settings_after.txt`）：

```
accelerometer_rotation = 1
stay_on_while_plugged_in = 0
screen_brightness = 70
```

（baseline 对应值：`accelerometer_rotation=0`、`stay_on_while_plugged_in=0`、`screen_brightness=62`。）

**装了什么 / 怎么卸**：

- 装入：`@tencent-connect/dsh-qqbot@0.5.6`（通过 dsh Web UI → 插件 → 添加插件 → 本地 tarball `/sdcard/Download/tencent-connect-dsh-qqbot-0.5.6.tgz` 安装），并在插件页启用；安装位置 `/data/user/0/com.deepseek.harness/files/payload/dshhome/profiles/web`。
- 卸载：dsh Web UI → 侧栏「插件」→「已安装」→ QQ 机器人 (dsh-qqbot) → 卸载（或 `dsh plugin --profile web remove @tencent-connect/dsh-qqbot`）。本次按任务要求**保留已安装**。
- 与插件有关的外发/副作用（声明）：插件在主人手动扫码后由插件自身完成绑定，把 appId/appSecret 写入同一 profile 的 `cordis.patch.yml`，并连接 `api.bot.qq.com` 收发 QQ 消息；这是插件自身行为，已随安装授权包含。

---

## 2.5 证据目录

脱敏证据（可进公开库）：`G:\code\dsh-android\docs\reports\evidence-2026-12-17\`

```
device/
  env.txt
  baseline/{global,system,secure,power,audio,doze_whitelist,packages,getprop,pkg_dsh}.txt
  after/{同上 9 文件 + key_settings_after.txt + diff-global.txt + diff-system.txt + diff-secure.txt}
logs/
  dsh-web.before.txt        # 开工时日志尾部（15 行 / 1300 B）
  dsh-web.after.txt         # 测试后新增行摘录（已脱敏：token/task_id/AppID）
  logcat-excerpt.txt        # logcat -s DeepSeekHarness 摘录（已脱敏）
ui/
  step2_install_query_error.txt   # 安装报错原文 + tarball 安装输出
  step3_plugin_loaded_notes.txt   # 启用后界面文本
  step4_qqbot_page_notes.txt      # 绑定后 QQ 机器人设置页文本（OpenID/AppID 已脱敏）
  step4b_qq_session_notes.txt     # QQ 图片消息会话、注入内容、工具、网络观察
```

原始证据（含设备序列号/私人界面，被 `.gitignore` 覆盖，仅留本地）：`G:\code\dsh-android\docs\reports\evidence-2026-12-17-raw\`

```
screenshots/*.png           # 全流程原始截图（含锁屏/壁纸等私人界面）
ui/*.xml                    # uiautomator 原始界面树（含 OpenID/AppID/QQ 媒体 URL 等）
dsh-web.*raw*.txt           # 原始日志（含 token / task_id）
logcat-*.txt                # 原始 logcat
net-tcp*-uid10264.txt       # uid 10264 网络连接原表
```

> 脱敏说明：公开报告与 `evidence-2026-12-17/` 中不含设备序列号明文、dsh 本地 token URL 明文、二维码 task_id、QQ OpenID、QQ 号、AppID 明文（仅留 `1906****`）；原图/原日志里的一性次绑定链接 `connect.html?task_id=...` 已使用并失效，原件只在 raw 目录。

---

## 2.6 §8 踩坑记录

### 开工前 5 行坑预估（写在动手前）

1. **恢复默认 ≠ 恢复原状**：设备设置原值可能是故意设的（如 `accelerometer_rotation=0`）。避法：全程禁 `settings put`/`svc`，唯一唤醒用 `input keyevent KEYCODE_WAKEUP`；收尾 diff 必须与 baseline 一致。
2. **改了又改回来 ≠ 没发生**：能不动就不动。避法：除了已授权的「装这一个插件 + 引擎重启」，不碰任何系统设置/别的 App；不主动调 `svc power stayon`。
3. **扫码链接/凭据风险**：日志里会出现带 token 的 URL、一次性 task_id 链接。避法：公开报告里脱敏，只写「有/无 token URL」；二维码和原图进 `evidence-2026-12-17-raw/`。
4. **日志看不见 ≠ 没装上**：非 debuggable，原生控制台插件页只有 11 个固定开关；日志在 `/sdcard/DeepSeekHarness/dsh-web.log` + `logcat -s DeepSeekHarness`。避法：以 dsh Web UI 的 Plugins 页 + `dsh-web.log` 新增行为判据，先 `ls /sdcard | grep -i deepseek` 找真实目录。
5. **引擎冷启动慢 + 界面误触**：首次引擎/解压可能很久；手机内 AI 不能代为点确认。避法：判定失败前等够时间（看日志有在动）；全部界面操作由 adb 点，不改 APK/内核，构建脚本审批不点允许。

### 收工后回填（坑 / 根因 / 解法 / 下次怎么避）

1. **坑：包名在线安装两次都卡在 `pnpm view ... spawn view EACCES`，看起来像网络/版本不兼容，实际不是。**
   - 根因：dsh-android 内置 `bin/pnpm` wrapper 把 `--config.package-import-method=copy` 放在参数最前，pnpm 入口 `switch (argv[0])` 对 `view` 的「透传 npm」分支失效，转而把 `view` 当外部命令 spawn → EACCES。
   - 解法：按任务书改走备选 2b 本地 tarball（`pnpm add` 不经过 `pnpm view`），安装成功；未改 App/内核/插件。
   - 下次怎么避：遇到 `pnpm view` / `pnpm outdated` 这类透传 npm 的子命令在手机上报 `spawn <cmd> EACCES`，先怀疑宿主 wrapper 前置参数；插件测试可直接用本地 tarball，避免依赖 `pnpm view` preflight（或等宿主修 wrapper，不要在测试里改源码）。
2. **坑：`dsh-web.log` 里看不到「凭据未配置，启动扫码绑定...」这类 `logger.info` 行，一度以为无日志可判。**
   - 根因：App 镜像的是 node stdout/stderr，Cordis `logger.info` 不走 stdout；插件里 `console.log` 的二维码/绑定成功/Bot ready 才会出现。
   - 解法：以 `console.log` 级输出（二维码、`✔ 扫码绑定成功!`、`[im-qqbot] Bot ready!`）与 Web UI 设置页状态为判据；logcat 仅作镜像对照。
   - 下次怎么避：先确认哪些插件日志走 `console.log`，不要拿 `logger.info` 文本去 grep `dsh-web.log`。
3. **坑：QQ 图片消息进来后，插件没有把本地下载路径给模型（user message 是远程 URL），模型自己 `curl` 才看到图。**
   - 根因：设备侧日志缺 `logger.warn/debug`（同坑 2）且 App 私有目录不可读，无法确认是 `downloadMediaAttachments` 失败还是被跳过；**无法归因**。
   - 解法：记录现象并按「模型自愈成功」记通过；不猜原因、不改插件/内核。
   - 下次怎么避：同类测试如需确认媒体下载，可先设计从 UI/日志可观测路径，或测试前约定可读的落盘位置；不要在无日志时臆测网络原因。
4. **坑：收工快照出现设置漂移（`accelerometer_rotation` 0→1、`screen_brightness` 62→70、`display_color_mode` 271→258，另有 3 个 global BLE 键变化）。**
   - 根因：本测试全程未执行 `settings put`/`wm`/`svc`；属于系统/主人用机期间的自然变更（`screen_brightness_mode=1` 自动亮度开着），非测试命令所致。
   - 解法：在报告中完整 diff 披露，未擅自用 `settings put` 改回；**主人明确选择「保持现状，不动系统设置」**，故未还原。
   - 下次怎么避：基线/收尾对照必须逐项 diff 并把「非本测试命令所致」的核查过程写清；是否用 `settings put` 还原必须先问主人，别自作主张。
5. **坑：`uiautomator dump` 后 `/sdcard/_dsh_ui.xml` 残留；`input text` 输入 `@/._` 等字符会被 FlyIME 改写成 `05..6`，导致包名输错。**
   - 根因：IME 自动补全/重排 + `input text` 一次输入整串；`adb shell input text` 不稳定。
   - 解法：先 Ctrl+A 清空，再分小段输入（如 `@tencent-connect`、`/dsh-qqbot`、`@`、`0`、`.`、`5`、`.`、`6`），每段停顿后核对 EditText 文本；每次 dump 后立即 `rm /sdcard/_dsh_ui.xml`。
   - 下次怎么避：输入类 UI 操作一律分段并 dump 回读验证；临时文件固定清理并收尾复查。

---

## 收工自查清单

- [x] 系统设置快照 diff 已写清：`accelerometer_rotation`/`stay_on_while_plugged_in`/`screen_brightness` 与 baseline 差异已披露（漂移 3 项非本测试命令，主人确认保持现状）
- [x] 另一台设备没被碰过（本次 adb 仅 1 台设备，所有命令都带 `-s <serial>`）
- [x] 没有做 §3 禁止的动作（未自己扫 QR、未填凭据、未 settings put、未装/卸别的 App；无 `svc power stayon true`）
- [x] 没改任何仓库代码、没改 APK/内核（只写报告与证据目录）
- [x] 自己留在手机上的临时文件已清理（`_dsh_ui.xml` 已删，tarball 已删）
- [x] 报告里没有明文 token / 序列号明文 / QQ OpenID / QQ 号 / Key（已用 `49aa****`、`1906****`、`<已脱敏>`）
- [x] 报告落盘 + 已回报绝对路径
