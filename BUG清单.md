# BUG 清单

> 长期台账。一条 bug 一行，状态变更时更新，不删历史。
> 详细报告在 `报告-*.md`，GitHub issue 见链接列。

| ID | 现象 | 层归属 | 状态 | 记录 |
|---|---|---|---|---|
| B-001 | 点搜索会话后抽屉点不动，整页像卡死 | 本仓库 layout 补丁 | 已修（1.21.10） | [issue #2](https://github.com/Kagurazaka135/dsh-android/issues/2)、`报告-2026-11-12-搜索卡死与粘贴截断.md` §2 |
| B-002 | 长文本粘贴有时只剩最后一段（复现不稳定） | **未定**：输入法重切 composing ／ 本仓库 focusin 的 blur 抢焦点，两者都能造出症状 | 未修，只检测留证 | [issue #3](https://github.com/Kagurazaka135/dsh-android/issues/3)、`报告-2026-11-12-搜索卡死与粘贴截断.md` §3；任务书 `任务书-2026-11-12-Copilot-BugB-粘贴截断.md`；2026-11-26 复测：桌面 paste 8 档（200~32000 字）全完整，真机 IME 路径自动化不可达、未测 |
| B-003 | **确认弹窗对脚本点击零防护**：`input tap` 点「允许一次」直接放行；100/500/1500ms 三组连点全部放行，无人机判定 | 权限闸（`Consent.java`） | **未修**（2026-11-27 主人定：不做交互特征判定，这条路防不住 AI） | `真机测试报告-2026-11-26-确认弹窗与长文本截断.md` §2 A1/A2；证据 `evidence-2026-11-26/logcat-A1.txt`。**2026-11-28 补测已排除两条旁路**：`android_tap(text=)` 被 `getRootInActiveWindow()` 天然挡住（弹窗非 active window）、shell `sendevent` 被 SELinux 拦（写拦读放）——详见 `调研-2026-11-27-…md` §F |
| B-004 | **静默 fail-open 兜底**：3081（过 Guard）失败时，shizuku 插件**无声降级**到 rish（`app_process` 直接 spawn，完全不过 Guard）。触发窗口=App 冷启动 Shizuku binder 未就绪的几十秒 | 插件 `dsh-tool-shizuku` + App `shellViaShizuku` 失败路径 | **未修，已记账**（2026-11-27 主人定：攒改动一起打包） | `真机测试报告-2026-11-26-…md` §9；证据 `evidence-2026-11-27/`。代码：`plugins/dsh-tool-shizuku/lib/index.js:219-228`（无 exit_code 即退兜底，零日志）、`MainActivity.java:2731-2740`（失败返回无 exit_code，零日志）。**修法候选：砍掉 rish 兜底 + 两侧补日志** |
| B-005 | **`bash-local` 完全不过 Guard**：模型日常用的 bash 在 Node 里直接 spawn 子进程，不经 App HTTP → LocalAuth → Guard | dsh 上游 `dsh-bash-local` 架构 | **未修，已记账**（独立缺口，改动大） | 同上报告 §2 A3 例外通道；代码 `dsh-patches/overlay/.../dsh-bash-local/lib/index.js`。权限天花板=App uid（不能改系统、不能 force-stop），但可读 App 私有目录（会话/token 文件）、可改插件与 `mobile.js` |
| B-006 | **确认弹窗无倒计时** | 设计 | **不修**（2026-11-27 主人定：倒计时给人紧迫感，是负面设计；真正问题是「防 AI 自己点」不是「防人误点」） | `真机测试报告-2026-11-26-…md` §2 A6；代码 `Consent.buildRoot` 无秒数 View |
| B-007 | **插件页「添加插件」按包名在线安装必挂**：`pnpm view ... spawn view EACCES`（npm 官方源 / npmmirror 同错）；本地 tarball 安装正常 | 本仓库补丁（`build.sh` 生成的 `bin/pnpm` wrapper） | **已修 + 真机验证通过**（2026-12-17，重打 APK 覆盖安装后「添加插件」填 `is-odd` → 界面回「这个包没有声明组合包，无法作为插件安装：is-odd declares no dsh.bundle」，说明 `pnpm view` 已成功取回元数据） | 真机报告 `真机测试报告-2026-12-17-腾讯QQ插件dsh-qqbot.md` §S2/S6；根因：wrapper 把 `--config.package-import-method=copy` 放在 `"$@"` 之前 → pnpm 10.18.3 启动器 `switch (argv[0])` 的 `view` 透传 npm 分支失效 → 落到 `runPnpm` 去 spawn 外部 `view`。桌面系统 pnpm 12.9.1 两种顺序都正常、内置 pnpm 10.18.3 正常顺序正常 → 不是上游 dsh 的锅。修法：`build.sh:314` / `compat/build.sh:174` / `devhome/payload/bin/pnpm:18` 把该参数挪到 `"$@"` 之后；另把 `bin/pnpm` 加进 `MainActivity.FORCE_OVERWRITE_PREFIXES`（覆盖升级 internal-patch 只补缺失文件，不加白名单老用户拿不到新 wrapper） |

---

## 设备状态污染（不是代码 bug，是流程事故）

| ID | 现象 | 原因 | 状态 |
|---|---|---|---|
| D-001 | 手机锁屏消失，只剩降亮度 | 自动化脚本 `svc power stayon true` 改写了 `stay_on_while_plugged_in=15`，收工没还原 | 已还原（2026-11-12 12:xx，实测三项均为默认值） |
| D-002 | **`accelerometer_rotation` 在真机测试期间反复 0→1** | **未知**——连续三轮（11-26 / 11-27 / 11-28）都出现，每轮测试方都自称零 `settings put` 该键 | **待查，未定论**；每轮已还原为 0 |

### D-002 · 自动旋转键连续三轮被改成 1

**现象**：三轮真机测试（2026-11-26 / 11-27 / 11-28）收工做快照 diff 时，都发现 `system accelerometer_rotation` 与 `accelerometer_rotation_inner` 从基线 **0 变成 1**。

**为什么可疑**：三次独立巧合的概率约 1/8。且三轮测试方（ZCode）都记录了「全程零 `settings put` 改这个键，直到还原动作本身」。同批出现的 `screen_brightness` 43→44/50 可被自动亮度解释，**旋转键没有这种解释**。

**已知的排除项**：
- 不是测试脚本改的（三轮的脚本与命令记录里都没有该键）
- 不是还原动作本身（还原是现象出现之后才做的）
- 主人的原状是 **0（故意关着）**——手机稍微一倾斜就翻转，很烦，见 `docs/方向锁定.md`

**待查方向（还没查）**：
1. 测试期间主人是否手动碰过控制中心的旋转开关
2. 是否有某个 App / MIUI 系统服务在特定条件下自动打开旋转（例如视频类 App、游戏加速、分屏切换）
3. 测试动作（多次 `am force-stop`、反复装包、App 重启）是否间接触发
4. 用 `settings` 的写入审计抓现行（注意：shell 写设置不留系统日志，可能抓不到）

**注意**：这也是「恢复默认 ≠ 恢复原状」的实例——默认可能是 1，主人的原状是 0，一律还原到 **0**。

### D-001 · 锁屏被自动化脚本吃掉

### D-001 · 锁屏被自动化脚本吃掉

**现象**：手机放着不动，屏幕不熄灭、不出现锁屏，只有 MIUI 把亮度压下去。拔掉充电线才恢复正常。

**根因**：排查脚本每轮开场都执行

```bash
svc power stayon true; input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard
```

后两条是本次操作（不改设置），**第一条是持久设置**——把 `settings global stay_on_while_plugged_in` 写成 `15`（AC | USB | 无线 | 座充全开），重启不恢复。设备当时正插 USB，于是屏幕永不熄灭，锁屏根本没有出现的机会。

会话记录里同一组合命令出现 **43 次**（每轮测试前一次），全部未回滚。

**排查要点**：先看 `dumpsys power | grep mStayOn` 和 `settings get global stay_on_while_plugged_in`，再怀疑锁屏本身。**注意排除项也要记录**：`lockscreen.disabled=0`（正常）、`screen_off_timeout=30000`（正常），只有 `stay_on` 一项异常。

**还原**：

```bash
adb shell svc power stayon false
adb shell settings get global stay_on_while_plugged_in   # 应为 0
adb shell dumpsys power | grep mStayOn                   # 应为 false
```

### 硬规则：动设备状态必须三件套

任何自动化任务（真机测试、脚本排查）**改动设备设置**时：

1. **改前报备** —— 说清改哪个键、改成什么、为什么非改不可
2. **改后声明** —— 报告里单列一节「设备状态变更」，逐条列出键与值
3. **收工还原** —— 交付前恢复原值并**验证恢复成功**（贴命令输出）

**适用范围**（非穷举）：屏幕常亮/超时、亮度、音量、勿扰、开发者选项、USB 调试授权、输入法、默认应用、电池优化白名单、时区与语言、动画缩放、锁屏设置。

**为什么**：手机是主人的日常设备，不是测试台。一个没还原的设置会让主人在完全无关的场合遇到怪异行为，而且因为"什么都没改过"而根本想不到去查设置——这次就查了半个晚上。

---

## B-001 · 点搜索后抽屉点不动

**一句话根因**：抽屉子节点写成条件表达式（`div` ↔ `Sidebar` 类型切换）→ React 卸载重挂整棵侧栏 → `searchRequest` 计数器的 effect 用旧值重放 → `expandSidebar()` → 与用户点击的 `toggleSidebar()` **相消**（一次点击 = 两次 toggle）。

**为什么只有点过搜索才出现**：没点搜索时计数器为 0，effect 直接 return，重挂无副作用。

**修法**：改成恒定结构 + `display: contents` 收起。

**同类坑**：**任何「包一层」的补丁都会改变 React 树形状**。判断一个包裹是否安全，标准不是「看起来一样」，是**元素类型是否稳定**。

---

## B-002 · 长文本粘贴只剩最后一段

**一句话根因**：输入法先把整段塞进 composing 区，再重切成更短的一段（`setComposingText` 是替换语义），最后只提交最后一段。

**已排除**：不是本仓库引入（桌面不复现、禁 mobile.js 不复现、`dsh-client-ui-conversation` 与上游逐字一致）；上游无长度阈值、无粘贴转附件。

**为什么不直接修**：任何「补回被覆盖文本」的做法都会与正常拼音纠错冲突（纠错同样是替换 composing 区）。

**当前做法**：`mobile-patch/mobile.js` 末尾检测段，判定「真后缀 + 长度不到一半 + 最长 ≥200 字」，只留证不改正文。

**同类坑**：**IMPORTANT：`setComposingText` 是替换不是追加**。凡是看到「长文本粘贴只保留结尾」，先怀疑 composing 区被重切，再去查代码里的截断逻辑。

---

## 待记（遇到再补）

- 记录格式：ID / 现象 / 层归属 / 状态 / 记录位置
- 层归属四选一：**本仓库补丁** / **上游 dsh** / **WebView·输入法** / **未定**
- 每条必须带「同类坑」一行——那是给下一次的自己看的
