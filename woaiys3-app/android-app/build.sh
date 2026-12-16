#!/bin/bash
# DeepSeek Harness 手机版 APK 构建脚本
# 需要开发环境（runtime/dshroot/.dsh 等），路径可通过环境变量覆盖
set -e
# Windows(Git Bash)：确保 MSYS 自动路径转换开启（javac/jar/aapt 需要 Windows 路径）
unset MSYS_NO_PATHCONV
# 开发环境主目录（runtime/dshroot/.dsh 所在位置）
# 本仓 fork：默认取仓库旁边的 devhome/payload（PC 交叉构建布局）；仍可用 DSH_DEV_HOME 覆盖
H="${DSH_DEV_HOME:-$(cd "$(dirname "$0")/../.." && pwd)/devhome/payload}"
export DSH_DEV_HOME="$H"
source "$H/build/env.sh"

# 本脚本所在目录（android-app/）
P="$(cd "$(dirname "$0")" && pwd)"
# android.jar 放 android-app/sdk/（可 export ANDROID_JAR 覆盖）
AJ="${ANDROID_JAR:-$P/sdk/android.jar}"
# javac 所在目录：优先 JAVA_BIN，否则从 DSH_DEV_HOME 推导（devhome 与 usr 同在 buildenv 下）
JAVA="${JAVA_BIN:-$H/../usr/lib/jvm/java-17-openjdk/bin}"
[ -x "$JAVA/javac" ] || { echo "!! 找不到 javac：$JAVA/javac（请 export JAVA_BIN=.../java-17-openjdk/bin）"; exit 1; }
# classpath 分隔符：Windows(Git Bash) 用 ';'，POSIX/Android 用 ':'（Windows 的 Java 程序不认 ':' 分隔）
# Windows 上 d8/apksigner 是 .bat（bash 不会自动补 .bat 后缀，显式指定）
CP_SEP=":"
D8="d8"
APKSIGNER="apksigner"
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) CP_SEP=";"; D8="d8.bat"; APKSIGNER="apksigner.bat" ;;
esac
# 签名密钥（自行准备，不入仓库）
KEY="$P/release.jks"

# ── 权限 flavor 校验（放在所有副作用之前：未知值必须立刻退出，且不动任何产物）──────────
# 默认 confirm：带确认。plain 只允许源码显式指定 —— Releases 只发 confirm。
BUILD_FLAVOR="${BUILD_FLAVOR:-confirm}"
case "$BUILD_FLAVOR" in
  confirm|plain) ;;
  *) echo "!! 未知 BUILD_FLAVOR=$BUILD_FLAVOR（只支持 confirm / plain）"; exit 2 ;;
esac
echo "== 权限 flavor: $BUILD_FLAVOR =="
# 先删掉上一次的 APK：构建失败时目录里绝不能留一个"看起来是新的"旧包
# （验收要求：confirm 包 guard 没参与编译 → 失败且不产出 APK）。
rm -f "$P/DeepSeekHarness.apk"

echo "== 0/7 组装 payload =="
# v1.19.0 硬闸门：payload 里的 JSON/YAML 绝不能带 UTF-8 BOM ——
# node 的 JSON.parse 会因为 BOM 直接抛 SyntaxError，表现为"引擎起不来"（真机实锤过一次）。
BOMHIT=$(find "$H/dshroot" "$H/.dsh" \( -name '*.json' -o -name '*.yml' -o -name '*.yaml' \) -type f 2>/dev/null \
  | xargs -r grep -l $'^\xEF\xBB\xBF' 2>/dev/null | head -5)
if [ -n "$BOMHIT" ]; then
  echo "!! 以下文件带 UTF-8 BOM，会让引擎解析失败（请用无 BOM 的 UTF-8 重写）："
  echo "$BOMHIT"
  exit 1
fi
echo "  BOM 闸门：payload 内 JSON/YAML 无 BOM ✓"
# 移动端适配注入（mobile.css，不覆盖原生 index.html，DSH 更新后也自动重新注入）
sh "$P/../mobile-patch/inject.sh"

# 清理旧产物：Windows 上 rm -rf 会偶发 Permission denied（刚写出的 2.5 万个文件正被杀软扫描，
# 句柄未释放），set -e 下整次构建会静默死在第一步（实测 2026-10-13：日志只到 inject.sh 就 exit 1）。
# 重试 3 次，仍失败退到 cmd rd（Windows 原生删除，对文件锁更宽容）。
clean_dir() {
  _d="$1"
  [ -e "$_d" ] || return 0
  for _i in 1 2 3; do
    if rm -rf "$_d" 2>/dev/null; then break; fi
    sleep 2
  done
  if [ -e "$_d" ] && command -v cmd >/dev/null 2>&1; then
    _w="$(cygpath -w "$_d" 2>/dev/null || printf '%s' "$_d")"
    cmd //c rd /s /q "$_w" >/dev/null 2>&1 || true
  fi
  if [ -e "$_d" ]; then
    echo "!! 无法清理旧目录：$_d（请手动删除后重跑）"
    exit 1
  fi
}
clean_dir "$P/staging"; clean_dir "$P/out"; clean_dir "$P/assets"
mkdir -p "$P/staging/runtime/bin" "$P/staging/runtime/lib" \
         "$P/staging/runtime/etc" \
         "$P/staging/bin" "$P/staging/dshroot" \
         "$P/staging/dshhome/profiles/web" "$P/assets"

# ── 权限 flavor：生成 BuildInfo + 选 flavor（默认 confirm：带确认）────────────────────
# 为什么要构建期定死：开关要是模型能拨，需要限制的人会被它拨掉，不需要的人会被它拨回来。
# flavor 编成 dex 里的常量（BuildInfo.FLAVOR），不是运行时探测 —— 类加载失败有四种原因，
# 只有「没编进去」该放行；用「找不到就放行」等于把「坏了」当成「没有」。
GUARD_SRC="$P/src/com/deepseek/harness/guard"
FLAVOR_SRC="$P/src/com/deepseek/harness/flavor"
[ -d "$GUARD_SRC" ] || { echo "!! 缺 guard 目录：$GUARD_SRC"; exit 1; }
for f in Guard.java Decision.java GuardImpl.java Channel.java Consent.java; do
  [ -f "$GUARD_SRC/$f" ] || { echo "!! 缺 guard/$f"; exit 1; }
done
[ -f "$FLAVOR_SRC/BuildInfo.$BUILD_FLAVOR.java" ] || { echo "!! 缺 flavor/BuildInfo.$BUILD_FLAVOR.java"; exit 1; }
mkdir -p "$P/out/gen/com/deepseek/harness"
cp "$FLAVOR_SRC/BuildInfo.$BUILD_FLAVOR.java" "$P/out/gen/com/deepseek/harness/BuildInfo.java"
# 构建期断言：生成物里的常量必须就是本次 flavor（防止拷错/模板写错静默编成另一个包）
grep -q "FLAVOR = \"$BUILD_FLAVOR\"" "$P/out/gen/com/deepseek/harness/BuildInfo.java" \
  || { echo "!! BuildInfo 生成物与 BUILD_FLAVOR=$BUILD_FLAVOR 不符，中止"; exit 1; }
# confirm 包里 guard 规则必须是真规则，不能是空壳（空壳会让 confirm 静默等于 plain）
if [ "$BUILD_FLAVOR" = "confirm" ]; then
  [ -f "$GUARD_SRC/GuardImpl.java" ] || { echo "!! confirm 包缺 guard/GuardImpl.java，中止"; exit 1; }
  grep -q "return Decision.deny" "$GUARD_SRC/GuardImpl.java" \
    || { echo "!! confirm 包的 guard/GuardImpl.java 没有拒绝分支（疑似空壳），中止"; exit 1; }
fi
echo "  权限 flavor: $BUILD_FLAVOR（BuildInfo 已生成到 out/gen）"

# Termux 共存修复（v1.7.4）：内置 node 在 Termux 环境编译，OPENSSLDIR 编译死为
# /data/data/com.termux/files/usr。装了 Termux 的设备读其 openssl.cnf 触发 EACCES，
# node 启动即崩；没装 Termux 时靠 ENOENT 静默才碰巧正常。App 启动引擎时注入
# OPENSSL_CONF 指向本文件（最小配置，显式激活内置 default provider，无需外部模块）。
cat > "$P/staging/runtime/etc/openssl.cnf" <<'EOF'
openssl_conf = openssl_init

[openssl_init]
providers = provider_sect

[provider_sect]
default = default_sect

[default_sect]
activate = 1
EOF

cp -L "$H/runtime/bin/node" "$P/staging/runtime/bin/node"
# Android 内置 ripgrep（grep/glob 工具用，@vscode/ripgrep 无 android 平台包）：
# rg 由 dsh-tool-fs-search 在 @vscode/ripgrep 解析失败后回退查找（runtime/bin/rg）
if [ -f "$H/runtime/bin/rg" ]; then
  cp -L "$H/runtime/bin/rg" "$P/staging/runtime/bin/rg"
  chmod +x "$P/staging/runtime/bin/rg"
  echo "  内置 rg: runtime/bin/rg"
# Android 内置 curl（AI 的 bash 工具用，Android 系统不带 curl）：
# termux 静态构建（NDK r29，interpreter /system/bin/linker64），依赖 libcurl/libnghttp2/3/ngtcp2/libssh2/openssl
if [ -f "$H/runtime/bin/curl" ]; then
  cp -L "$H/runtime/bin/curl" "$P/staging/runtime/bin/curl"
  chmod +x "$P/staging/runtime/bin/curl"
  echo "  内置 curl: runtime/bin/curl"
fi
fi

for f in $(find "$H/runtime/lib" -maxdepth 1 -type f); do
  cp -L "$f" "$P/staging/runtime/lib/"
done

cat > "$P/staging/runtime/lib/LINKS.txt" <<'EOF'
libcrypto.so	libcrypto.so.3
libicudata.so	libicudata.so.78.3
libicudata.so.78	libicudata.so.78.3
libicui18n.so	libicui18n.so.78.3
libicui18n.so.78	libicui18n.so.78.3
libicuio.so	libicuio.so.78.3
libicuio.so.78	libicuio.so.78.3
libicutest.so	libicutest.so.78.3
libicutest.so.78	libicutest.so.78.3
libicutu.so	libicutu.so.78.3
libicutu.so.78	libicutu.so.78.3
libicuuc.so	libicuuc.so.78.3
libicuuc.so.78	libicuuc.so.78.3
libsqlite3.so	libsqlite3.so.3.53.4
libsqlite3.so.0	libsqlite3.so.3.53.4
libssl.so	libssl.so.3
libz.so	libz.so.1.3.2
libz.so.1	libz.so.1.3.2
EOF

# 补全 soname 为实体文件（关键修复）：
# jar 打包会把符号链接压平成普通内容，且部分设备解压后无法创建软链接（FUSE/权限），
# 导致 node 启动报 "library libz.so.1 not found"。这里直接把链接目标复制成同名实体文件，
# 动态加载器按名字找文件即可，不依赖任何链接支持。
cd "$P/staging/runtime/lib"
while IFS=$'\t' read -r _link _target; do
  case "$_link" in ""|\#*) continue ;; esac
  [ -n "$_target" ] || continue
  if [ ! -e "$_link" ] && [ -f "$_target" ]; then
    cp -L "$_target" "$_link"
    echo "  soname 实体化: $_link"
  fi
done < LINKS.txt
cd - >/dev/null

mkdir -p "$P/staging/dshroot/lib"
# 两个排除项：
#   1) dsh 的 node_modules/.bin（原脚本即排除）
#   2) dsh/node_modules/@deepseek-ai/dsh —— 开发树里被误造的「dsh 自我递归嵌套」
#      （实测 632 层、路径约 19000 字符）。tar 的 --exclude 会在深入前跳过它，
#      构建产物不需要它，复制耗时也从「卡死」降到数分钟。
# ⚠ 不要在这里改用 robocopy：它遇到这棵病态目录会不返回（实测挂住）或报错 16。
( cd "$H/dshroot/lib" && tar cf - --exclude='./node_modules/@deepseek-ai/dsh/node_modules/.bin' --exclude='./node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh' . ) \
  | ( cd "$P/staging/dshroot/lib" && tar xf - )

# 跟踪进仓的插件副本覆盖 devhome 里的旧拷贝：
# devhome/ 是 gitignored 的二进制挖取产物，里面的插件可能落后于 woaiys3-app/plugins/。
# 权限相关的客户端超时（等原生确认框）就改在插件里 —— 不覆盖的话真机跑的还是旧的 8s 超时。
PLUGINS_SRC="$P/../plugins"
DH_MODULES="$P/staging/dshroot/lib/node_modules/@deepseek-ai/dsh/node_modules"
if [ -d "$PLUGINS_SRC" ] && [ -d "$DH_MODULES" ]; then
  for _plug in "$PLUGINS_SRC"/*/; do
    _name="$(basename "$_plug")"
    if [ -d "$DH_MODULES/$_name" ]; then
      # 只同步运行所需的两项：package.json 与 lib/（目录里可能有人手放的历史副本，别一起搬）
      [ -f "$_plug/package.json" ] && cp "$_plug/package.json" "$DH_MODULES/$_name/package.json"
      if [ -d "$_plug/lib" ]; then
        mkdir -p "$DH_MODULES/$_name/lib"
        cp -r "$_plug/lib"/* "$DH_MODULES/$_name/lib/"
      fi
      echo "  插件同步: $_name（以 woaiys3-app/plugins/ 为准）"
    fi
  done
fi

# dshroot 版本标记：App 用它判断「外部 /sdcard/DeepSeekHarness/dshroot」是否需要补齐。
# 外部已有的文件永不覆盖（保留 AI 运行时修改），缺失文件才从 APK 补上。
DSHROOT_REV="$(date +%Y%m%d%H%M%S)"
echo "$DSHROOT_REV" > "$P/staging/dshroot/REVISION"
echo "$DSHROOT_REV" > "$P/assets/dshroot_revision.txt"

# 内核树布局标记：布局本身变了（如依赖树结构换了）必须全量重推 dshroot。
# 否则同内核升级走 fast 同步（只补白名单文件），整棵树仍是旧结构，修好的补丁包不生效。
DSHROOT_LAYOUT="hoisted-1"
echo "$DSHROOT_LAYOUT" > "$P/assets/dshroot_layout.txt"

# 内核版本标记（v1.5.2 慢启动修复）：REVISION 是构建时间戳，每次构建都变；
# App 用它区分「同内核升级（内容几乎不变，快速同步即可）」与「内核升级（新增文件，需全量补齐）」。
DSHROOT_PKG_JSON="$P/staging/dshroot/lib/node_modules/@deepseek-ai/dsh/package.json"
if [ -f "$DSHROOT_PKG_JSON" ]; then
  grep -m1 '"version"' "$DSHROOT_PKG_JSON" | sed -E 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/' > "$P/assets/dshroot_kernel_version.txt"
  echo "  内核版本标记: $(cat "$P/assets/dshroot_kernel_version.txt")"
else
  echo "  !! 未找到 dsh/package.json，内核版本标记留空（App 将保守全量补齐）"
  : > "$P/assets/dshroot_kernel_version.txt"
fi

# ── 内核树清单（自修复功能 ①「清单式一致性证明」的随包数据）─────────────────────────
# 为什么必须有：项目历史反复出现"引擎起不来 → 只能清数据"，而每次都要人工猜是哪棵树/哪个文件坏了。
# 有了这份清单，App 的自检页能给出**具体哪个文件缺失/内容不符**，而不是"感觉坏了"。
# 位置：assets/kernel-manifest.tsv（未压缩文本，APK 内会被 deflate；App 侧流式读，无需 gzip 解码）。
# 时机：必须在这里 —— dshroot 已经完整拷进 staging、且 REVISION 标记已写，清单要覆盖最终形态。
# ⚠ 用**构建机自己的 node**，不是 staging 里那个（那是 arm64、给手机用的，PC 上跑不了，
#   而且 cp -L 后没有执行位 —— 第一版就是这么静默跳过、包出来了却没有清单）。
MANIFEST_GEN="$P/tools/manifest-gen.mjs"
[ -f "$MANIFEST_GEN" ] || { echo "!! 缺 tools/manifest-gen.mjs（应在 android-app/tools/ 下），中止构建"; exit 1; }
HOST_NODE="$(command -v node 2>/dev/null || true)"
if [ -n "$HOST_NODE" ]; then
  # 直接传 /d/... 形式的路径：Git Bash(MSYS) 会自动转成 Windows 形式给 node.exe（实测可行）；
  # 不要加 MSYS2_ARG_CONV_EXCL —— 那会得到 D:\d\dsh\... 这种被毁掉的路径。
  "$HOST_NODE" "$MANIFEST_GEN" "$P/staging/dshroot" "$P/assets/kernel-manifest.tsv" \
    || { echo "!! 内核树清单生成失败，中止构建"; exit 1; }
  [ -f "$P/assets/kernel-manifest.tsv" ] || { echo "!! 清单文件没生成出来，中止构建"; exit 1; }
  MLINES=$(wc -l < "$P/assets/kernel-manifest.tsv")
  [ "$MLINES" -ge 1000 ] || { echo "!! 内核树清单只有 $MLINES 行，明显不完整，中止构建"; exit 1; }
  echo "  内核树清单闸门：$MLINES 行 ✓（$(stat -c%s "$P/assets/kernel-manifest.tsv") 字节）"
else
  echo "  !! 构建机上找不到 node，无法生成内核树清单 —— 这条包的自检页会显示「本包不带清单」"
  echo "     （不是致命错误，但自修复功能 ①「清单式一致性证明」在这个包里不可用）"
fi

# ── 随包脚本：会话级自愈（自修复功能 ③「只降级坏附件那一条消息」）的执行工具 ────────────────
# 为什么必须有：坏附件（文件头合法但 IDAT 损坏的 PNG 等）一旦作为 tool_result 进历史，
# **每次请求都复现**，用户只能放弃整条会话（v1.15.1 记录过两条）。App 侧把它复制到私有目录后
# 交给 payload 自带的 node 执行（assets 不是真实路径，node 读不了）。
# 硬闸门：缺文件 / 明显截断 / 丢了关键函数 → 中止构建，避免"包出去了、修复功能却静默不可用"。
HEAL_SCRIPT="$P/tools/session-heal.mjs"
[ -f "$HEAL_SCRIPT" ] || { echo "!! 缺 tools/session-heal.mjs（会话级自愈的执行工具），中止构建"; exit 1; }
cp "$HEAL_SCRIPT" "$P/assets/session-heal.mjs" || { echo "!! 拷贝 session-heal.mjs 到 assets 失败，中止构建"; exit 1; }
HLINES=$(wc -l < "$P/assets/session-heal.mjs")
[ "$HLINES" -ge 100 ] || { echo "!! session-heal.mjs 只有 $HLINES 行，明显不完整，中止构建"; exit 1; }
grep -q 'function healSession' "$P/assets/session-heal.mjs" || { echo "!! session-heal.mjs 缺少 healSession 实现，中止构建"; exit 1; }
grep -q 'zstdCompressSync' "$P/assets/session-heal.mjs" || { echo "!! session-heal.mjs 缺少帧重压缩能力，中止构建"; exit 1; }
grep -q 'ATTACHMENT_CORRUPT' "$P/assets/session-heal.mjs" || { echo "!! session-heal.mjs 缺少坏附件分类，中止构建"; exit 1; }
echo "  会话自愈脚本闸门：$HLINES 行 ✓（assets/session-heal.mjs）"

# ── 随包脚本：会话管理（列表 / 删除到回收站 / 恢复 / 彻底删除）─────────────────────────────
# 用户 2026-10-04：App 里原来**没有删除会话的入口**，话题只能一直堆着。删的时候先移进回收站
# （<dshHome>/sessions-deleted，在 sessions 之外），真删只在回收站里做。
ADMIN_SCRIPT="$P/tools/session-admin.mjs"
[ -f "$ADMIN_SCRIPT" ] || { echo "!! 缺 tools/session-admin.mjs（会话管理），中止构建"; exit 1; }
cp "$ADMIN_SCRIPT" "$P/assets/session-admin.mjs" || { echo "!! 拷贝 session-admin.mjs 到 assets 失败，中止构建"; exit 1; }
ALINES=$(wc -l < "$P/assets/session-admin.mjs")
[ "$ALINES" -ge 100 ] || { echo "!! session-admin.mjs 只有 $ALINES 行，明显不完整，中止构建"; exit 1; }
grep -q 'function listSessions' "$P/assets/session-admin.mjs" || { echo "!! session-admin.mjs 缺少 listSessions，中止构建"; exit 1; }
grep -q 'sessions-deleted' "$P/assets/session-admin.mjs" || { echo "!! session-admin.mjs 缺少回收站逻辑，中止构建"; exit 1; }
echo "  会话管理脚本闸门：$ALINES 行 ✓（assets/session-admin.mjs）"

cat > "$P/staging/bin/bash" <<'EOF'
#!/system/bin/sh
exec /system/bin/sh "$@"
EOF
chmod +x "$P/staging/bin/bash"
# 内置 pnpm（v1.15.3）：插件管理的「添加插件」全程 pnpm add，而 payload 原本不带 pnpm → 退出码 127，
# 三种输入（本地目录 / 包名 / GitHub 地址）全装不上。这里把 pnpm 的纯 JS bundle 一起打进 payload：
#   payload/bin/pnpm  ← wrapper（payload/bin 在引擎 PATH 上，所以插件管理器能直接找到 pnpm）
#   payload/pnpm/     ← pnpm 本体（bin/pnpm.cjs + dist/pnpm.cjs 等）
# 取舍：不带 dist/node_modules（实测安装流程不依赖它，省 9MB）；不带 *.node
#      （本项目 payload 红线=不带原生模块，且 pnpm 只提供 darwin/win32 的）。
if [ -d "$H/pnpm" ]; then
  rm -rf "$P/staging/pnpm"
  cp -r "$H/pnpm" "$P/staging/pnpm"
  cat > "$P/staging/bin/pnpm" <<'PNPMEOF'
#!/system/bin/sh
# DSH 内置 pnpm 包装脚本（Android 适配）
#  · 不能用 #!/usr/bin/env node —— Android 没有 /usr/bin/env
#  · node 优先走 PATH（App 启动引擎时已把 payload/runtime/bin 放进 PATH），兜底按自身位置推导
#  · 默认 copy 导入：app 私有目录（SELinux）与 FUSE 外部存储都拒绝硬链接，pnpm 默认 hardlink 会失败
SELF="$0"
case "$SELF" in
  */*) ;;
  *) SELF=$(command -v pnpm 2>/dev/null) ;;
esac
DIR=$(cd "$(dirname "$SELF")" 2>/dev/null && pwd)
NODE=$(command -v node 2>/dev/null)
[ -x "$NODE" ] || NODE="$DIR/../runtime/bin/node"
if [ -z "$DIR" ] || [ ! -f "$DIR/../pnpm/bin/pnpm.cjs" ]; then
  echo "dsh: 内置 pnpm 缺失（$DIR/../pnpm/bin/pnpm.cjs）" >&2
  exit 127
fi
# --config 参数必须放 "$@" 之后：pnpm 启动器靠 argv[0] 判断 view/info 等是否需要透传给 npm，
# 放在前面会顶掉 argv[0]，让 view 变成被 spawn 的外部命令（Android 上直接 EACCES）
exec "$NODE" "$DIR/../pnpm/bin/pnpm.cjs" "$@" --config.package-import-method=copy
PNPMEOF
  chmod +x "$P/staging/bin/pnpm"
  echo "  内置 pnpm: bin/pnpm + pnpm/ ($(du -sh "$P/staging/pnpm" | cut -f1))"
else
  echo "  !! 未找到 pnpm/（插件管理「添加插件」将不可用）"
fi

# 内置 git（v1.15.5）：插件管理的「添加插件」支持 GitHub 地址（git 形态的 spec 会先 git ls-remote 探活），
# AI 自己也能用 git。payload 原本不带 git → 与 pnpm 同因（子进程找不到命令）。
#   payload/bin/git                  ← 主程序（在引擎 PATH 上；git 还要靠 PATH 里的 git 拉起远程助手）
#   payload/git/libexec/git-core/    ← git-remote-https / git-remote-http（独立二进制，非内建）
#   payload/git/templates/           ← 仓库模板（配 GIT_TEMPLATE_DIR）
# 取舍：不打包 libexec/git-core 里那 146 个与主程序同尺寸的硬链接副本（git-add/git-branch/… 多为内建，
#      由主程序在进程内处理）；不带 less（分页器，用 GIT_PAGER=cat 代替）。
#      依赖库 libiconv.so / libcharset.so 走 runtime/lib（已在 LD_LIBRARY_PATH 上）。
# ⚠ git 主程序的位置有两种 devhome 布局：上游 build.sh 假设 git/bin/git（组装前的树），
#   而从 release APK 挖出的 payload 已是**成品布局**——主程序在 bin/git、git/ 下只有 libexec+templates。
#   （实测 2026-10-13：只认前者时 cp: cannot stat …git/bin/git，整次构建在 payload 组装末尾 exit 1）
GIT_MAIN=""
if [ -f "$H/git/bin/git" ]; then GIT_MAIN="$H/git/bin/git"
elif [ -f "$H/bin/git" ]; then GIT_MAIN="$H/bin/git"; fi
if [ -n "$GIT_MAIN" ] && [ -d "$H/git/libexec/git-core" ]; then
  rm -rf "$P/staging/git"
  mkdir -p "$P/staging/git/libexec/git-core"
  cp -L "$GIT_MAIN" "$P/staging/bin/git"
  cp -L "$H/git/libexec/git-core/git-remote-https" "$P/staging/git/libexec/git-core/"
  cp -L "$H/git/libexec/git-core/git-remote-http"  "$P/staging/git/libexec/git-core/"
  cp -r "$H/git/templates" "$P/staging/git/templates"
  chmod +x "$P/staging/bin/git" "$P/staging/git/libexec/git-core/"*
  echo "  内置 git: bin/git (源 $GIT_MAIN) + git/ ($(du -sh "$P/staging/git" | cut -f1))"
else
  echo "  !! 未找到 git 主程序或 git/libexec（「添加插件」的 GitHub 地址输入与 AI 的 git 将不可用）"
fi

# 内置 Python（v1.16.0）：AI 常要跑脚本做数据处理/解析，payload 原本完全没有 python。
# 走项目既有老路（rg / curl / git / pnpm 都是这么来的）：Termux aarch64 deb 解包。
#   payload/bin/python3  ← wrapper（payload/bin 在引擎 PATH 上，AI 直接 python3 就能用）
#   payload/python/      ← 本体（bin/python3.14 + lib/python3.14 标准库 + lib-dynload）
# 依赖库统一走 runtime/lib（已在 LD_LIBRARY_PATH 上），本版新增 13 个 .so 及其 soname 实体名：
#   libpython3.14 / libandroid-support / libandroid-posix-semaphore / libbz2 / libcrypt /
#   libexpat / libgdbm(+compat) / liblzma / libncursesw / libpanelw / libreadline / libzstd
#   （libffi / libsqlite3 / libssl / libcrypto / libz / libc++_shared 早已随 node 带入，复用）
# 取舍：不带 include/（C 头）与 pkgconfig —— 只有现场编译 C 扩展才需要；
#      PYTHONHOME **不用设**：python 按 argv0 自推 prefix=<payload>/python（真机实测通过）。
if [ -d "$H/python" ]; then
  rm -rf "$P/staging/python"
  cp -r "$H/python" "$P/staging/python"
  cat > "$P/staging/bin/python3" <<'PYEOF'
#!/system/bin/sh
# DSH 内置 Python 包装脚本
#  · 不能用 #!/usr/bin/env python3 —— Android 没有 /usr/bin/env
#  · LD_LIBRARY_PATH 兜底：正常由 App 启动引擎时设好，这里防手工执行时缺库
SELF="$0"
case "$SELF" in
  */*) ;;
  *) SELF=$(command -v python3 2>/dev/null) ;;
esac
DIR=$(cd "$(dirname "$SELF")" 2>/dev/null && pwd)
[ -n "$LD_LIBRARY_PATH" ] || { LD_LIBRARY_PATH="$DIR/../runtime/lib"; export LD_LIBRARY_PATH; }
if [ -z "$DIR" ] || [ ! -x "$DIR/../python/bin/python3.14" ]; then
  echo "dsh: 内置 python 缺失（$DIR/../python/bin/python3.14）" >&2
  exit 127
fi
exec "$DIR/../python/bin/python3.14" "$@"
PYEOF
  chmod +x "$P/staging/bin/python3"
  cp "$P/staging/bin/python3" "$P/staging/bin/python"
  chmod +x "$P/staging/bin/python"
  cat > "$P/staging/bin/pip" <<'PIPEOF'
#!/system/bin/sh
# DSH 内置 pip 包装脚本（与 bin/python3 同源，只换 -m 参数）
SELF="$0"
case "$SELF" in
  */*) ;;
  *) SELF=$(command -v pip 2>/dev/null) ;;
esac
DIR=$(cd "$(dirname "$SELF")" 2>/dev/null && pwd)
[ -n "$LD_LIBRARY_PATH" ] || { LD_LIBRARY_PATH="$DIR/../runtime/lib"; export LD_LIBRARY_PATH; }
if [ -z "$DIR" ] || [ ! -x "$DIR/../python/bin/python3.14" ]; then
  echo "dsh: 内置 python 缺失（$DIR/../python/bin/python3.14）" >&2
  exit 127
fi
exec "$DIR/../python/bin/python3.14" -m pip "$@"
PIPEOF
  chmod +x "$P/staging/bin/pip"
  cp "$P/staging/bin/pip" "$P/staging/bin/pip3"
  chmod +x "$P/staging/bin/pip3"
  echo "  内置 python: bin/python3 + python/ ($(du -sh "$P/staging/python" | cut -f1))"
else
  echo "  !! 未找到 python/（AI 的 python / python3 将不可用）"
fi

# 内置 npm（v1.16.0）：AI 需要自己装 node 包。payload **已有 node v26.4.0**（引擎就跑在它上面，
# 且 runtime/bin 在引擎 PATH 上，AI 本就能直接 node xxx.js），但 Termux 的 nodejs 包不含 npm
# （npm 是单列的另一个 deb），所以「装 node 包」这条链是断的。
#   payload/bin/npm  ← wrapper → node + payload/npm/bin/npm-cli.js
#   payload/bin/npx  ← wrapper → node + payload/npm/bin/npx-cli.js
#   payload/npm/     ← npm 本体（bin/ lib/ node_modules/ package.json …）
# 取舍：裁掉 docs/（2.4M）与 man/（466K）—— 纯文档，运行时用不到，16M → 13M。
#      全局安装落点由 HOME 决定（App 里 HOME = filesDir，可写，无需额外配置）。
if [ -d "$H/npm" ]; then
  rm -rf "$P/staging/npm"
  cp -r "$H/npm" "$P/staging/npm"
  cat > "$P/staging/bin/npm" <<'NPMEOF'
#!/system/bin/sh
# DSH 内置 npm 包装脚本
#  · 不能用 #!/usr/bin/env node —— Android 没有 /usr/bin/env
#  · node 优先走 PATH（App 启动引擎时已把 payload/runtime/bin 放进 PATH），兜底按自身位置推导
SELF="$0"
case "$SELF" in
  */*) ;;
  *) SELF=$(command -v npm 2>/dev/null) ;;
esac
DIR=$(cd "$(dirname "$SELF")" 2>/dev/null && pwd)
NODE=$(command -v node 2>/dev/null)
[ -x "$NODE" ] || NODE="$DIR/../runtime/bin/node"
if [ -z "$DIR" ] || [ ! -f "$DIR/../npm/bin/npm-cli.js" ]; then
  echo "dsh: 内置 npm 缺失（$DIR/../npm/bin/npm-cli.js）" >&2
  exit 127
fi
#  · 全局安装落点改到 $HOME/.npm-global：默认前缀是 <payload>/runtime（payload 内，
#    升级会被覆盖，且未必可写）；HOME = App filesDir，可写且跨版本升级保留。
[ -n "$HOME" ] && { NPM_CONFIG_PREFIX="$HOME/.npm-global"; export NPM_CONFIG_PREFIX; }
exec "$NODE" "$DIR/../npm/bin/npm-cli.js" "$@"
NPMEOF
  chmod +x "$P/staging/bin/npm"
  cat > "$P/staging/bin/npx" <<'NPXEOF'
#!/system/bin/sh
# DSH 内置 npx 包装脚本（同 npm，只换入口）
SELF="$0"
case "$SELF" in
  */*) ;;
  *) SELF=$(command -v npx 2>/dev/null) ;;
esac
DIR=$(cd "$(dirname "$SELF")" 2>/dev/null && pwd)
NODE=$(command -v node 2>/dev/null)
[ -x "$NODE" ] || NODE="$DIR/../runtime/bin/node"
if [ -z "$DIR" ] || [ ! -f "$DIR/../npm/bin/npx-cli.js" ]; then
  echo "dsh: 内置 npx 缺失（$DIR/../npm/bin/npx-cli.js）" >&2
  exit 127
fi
exec "$NODE" "$DIR/../npm/bin/npx-cli.js" "$@"
NPXEOF
  chmod +x "$P/staging/bin/npx"
  echo "  内置 npm: bin/npm + bin/npx + npm/ ($(du -sh "$P/staging/npm" | cut -f1))"
else
  echo "  !! 未找到 npm/（AI 的 npm / npx 将不可用）"
fi

# Shizuku 运行时（rish dex）：独立放 assets 供权限界面检测，同时放 payload 供 DSH 插件调用
cp "$H/rish/rish_shizuku.dex" "$P/assets/rish_shizuku.dex"
mkdir -p "$P/staging/rish"
cp "$H/rish/rish_shizuku.dex" "$P/staging/rish/rish_shizuku.dex"
chmod 644 "$P/staging/rish/rish_shizuku.dex"

# v1.9 虚拟屏服务 jar（VirtualScreenServer）：独立于 App classes，供 app_process 特权加载。
# app_process -Djava.class.path 必须指向含 *.dex 的 jar（裸 dex 会报 Unsupported class loader）。
# 单独 javac 编译 src/.../vscreen/ 源码 → d8 成 classes.dex → jar 打包 → 放 assets（App 提取后传给引擎）
echo "== vscreen jar =="
VSC_SRC="$P/src/com/deepseek/harness/vscreen"
mkdir -p "$P/out/vsc-classes" "$P/out/vsc-dex"
if ls "$VSC_SRC"/*.java >/dev/null 2>&1; then
  # 虚拟屏核心是独立 shell 进程（app_process + 这个 jar），它也要过同一道 Guard：
  # 所以把 guard/、LocalAuth、Grant、BuildInfo 一起编进 jar（不是复制一份规则）。
  if "$JAVA/javac" -encoding UTF-8 -source 1.8 -target 1.8 -bootclasspath "$AJ" -d "$P/out/vsc-classes" \
      "$VSC_SRC"/*.java \
      "$GUARD_SRC"/*.java \
      "$P/src/com/deepseek/harness/LocalAuth.java" \
      "$P/src/com/deepseek/harness/Grant.java" \
      "$P/out/gen/com/deepseek/harness/BuildInfo.java" >"$P/out/vsc-javac.log" 2>&1; then
    ( cd "$P/out/vsc-classes" && "$D8" --release --lib "$AJ" --min-api 24 --output "$P/out/vsc-dex" $(find . -name '*.class' | sed 's|^\./||') ) 2>/tmp/vsc-d8.log || ( echo "  d8 retry"; cd "$P/out/vsc-classes" && find . -name '*.class' > "$P/out/vsc.rsp" && "$D8" --release --lib "$AJ" --min-api 24 --output "$P/out/vsc-dex" @"$P/out/vsc.rsp" 2>/tmp/vsc-d8b.log )
    if [ -f "$P/out/vsc-dex/classes.dex" ]; then
      # 用 jar 把 classes.dex 打成 jar（app_process 认含 dex 的 jar）
      ( cd "$P/out/vsc-dex" && "$JAVA/jar" cf "$P/assets/vscreen_shizuku.jar" classes.dex )
      echo "  vscreen_shizuku.jar: $(stat -c%s "$P/assets/vscreen_shizuku.jar") bytes"
      # v1.18.0：随包分发 jar 的 SHA-256 —— App 侧据此校验共享存储上的 jar 没被替换
      # （若缺失，App 会拒绝启动虚拟屏核心，见 VsreenBridgeService.expectedJarSha256）
      ( cd "$P/assets" && sha256sum vscreen_shizuku.jar | awk '{print $1}' > vscreen_jar_sha256.txt )
      echo "  vscreen_jar_sha256.txt: $(cat "$P/assets/vscreen_jar_sha256.txt")"
    else
      echo "  !! vscreen dex 生成失败（d8）"
    fi
  else
    echo "  !! vscreen javac 失败，日志：$P/out/vsc-javac.log"
    tail -10 "$P/out/vsc-javac.log"
  fi
else
  echo "  (无 vscreen 源码，跳过)"
fi
# v1.18.0 硬闸门：jar 与它的 SHA-256 必须同时存在，否则装机后虚拟屏会被拒绝启动
[ -f "$P/assets/vscreen_shizuku.jar" ] || { echo "!! assets/vscreen_shizuku.jar 缺失，中止构建"; exit 1; }
[ -f "$P/assets/vscreen_jar_sha256.txt" ] || { echo "!! assets/vscreen_jar_sha256.txt 缺失，中止构建"; exit 1; }
# confirm 包：虚拟屏 jar 里必须真的带着 Guard（否则核心侧那道判定等于不存在）
# jar 里只有 classes.dex（没有 .class 条目）；dex 的类描述符是明文，直接查它。
if [ "$BUILD_FLAVOR" = "confirm" ]; then
  for _cls in "Lcom/deepseek/harness/guard/GuardImpl;" "Lcom/deepseek/harness/guard/Guard;" "Lcom/deepseek/harness/BuildInfo;"; do
    grep -aq "$_cls" "$P/out/vsc-dex/classes.dex" \
      || { echo "!! confirm 包的虚拟屏 dex 缺 $_cls，中止"; exit 1; }
  done
fi

# 移动端适配资源：随 APK 打包，MainActivity 注入 WebView（不依赖服务器 dist）
cp "$P/../mobile-patch/mobile.css" "$P/assets/mobile.css"
cp "$P/../mobile-patch/mobile.js" "$P/assets/mobile.js"

# 控制台主题包四件套（v1.17.4）：规范 THEME-PACK-SPEC.md / console.schema.json / 示例 / 离线校验器。
# 随 APK 分发（assets/console-theme/），App 首次运行解到 /sdcard/<包名目录>/console/，
# 让跑在设备上的 AI 与用户都能直接读到（不必联网）。源目录 <仓库根>/console-theme/。
# ⚠ 四份源码各一份，改一处要同步四份（与 mobile.css 同理）。
CT_SRC="$P/../console-theme"
if [ -d "$CT_SRC" ]; then
  mkdir -p "$P/assets/console-theme"
  cp "$CT_SRC/THEME-PACK-SPEC.md" "$CT_SRC/console.schema.json" "$CT_SRC/console.example.json" "$CT_SRC/theme_pack_check.py" "$P/assets/console-theme/"
  for _ct in THEME-PACK-SPEC.md console.schema.json console.example.json theme_pack_check.py; do
    [ -f "$P/assets/console-theme/$_ct" ] || { echo "!! assets/console-theme/$_ct 缺失"; exit 1; }
  done
  echo "  控制台主题规范: assets/console-theme/（4 个文件）"
else
  echo "  !! 未找到 console-theme/（主题页的规范与自检入口将不可用）"; exit 1
fi

cp "$H/.dsh/cordis.patch.yml" "$P/staging/dshhome/"
printf '\n' >> "$P/staging/dshhome/cordis.patch.yml"
cat "$P/../config/android-bootstrap.patch.yml" >> "$P/staging/dshhome/cordis.patch.yml"
cp "$H/.dsh/profiles/web/cordis.patch.yml" "$P/staging/dshhome/profiles/web/"
cp "$H/.dsh/profiles/web/cordis.yml" "$P/staging/dshhome/profiles/web/"
cp "$H/.dsh/profiles/web/package.json" "$P/staging/dshhome/profiles/web/"
cp "$H/.dsh/profiles/web/pnpm-workspace.yaml" "$P/staging/dshhome/profiles/web/"
cp "$H/.dsh/settings.yaml" "$P/staging/dshhome/" 2>/dev/null   || cp "$H/.dsh/settings.yaml.imported" "$P/staging/dshhome/settings.yaml"   || { echo "!! 找不到 .dsh/settings.yaml（也没有 settings.yaml.imported），中止"; exit 1; }

# 第三方 dsh 插件：装到 $DSH_HOME/node_modules/。# dsh 解析插件裸包名（如 dsh-memory）时基准目录是 $DSH_HOME/profiles/web/，
# Node 逐级向上查找 node_modules 会命中 dshhome/node_modules —— 不能塞进 dshroot（那是内核自己的树）。
# 源 = 仓库内被跟踪的 memory/（dsh-memory 的一份副本，绝不放 gitignored 的 devhome）。
MEMORY_PLUGIN_SRC="$P/../../memory"
if [ ! -f "$MEMORY_PLUGIN_SRC/package.json" ]; then
  echo "!! 找不到记忆插件副本：$MEMORY_PLUGIN_SRC/package.json"; exit 1
fi
mkdir -p "$P/staging/dshhome/node_modules"
cp -r "$MEMORY_PLUGIN_SRC" "$P/staging/dshhome/node_modules/dsh-memory"
# 零依赖硬闸门：lib/ 里出现任何 @deepseek-ai 的 import/require，真机上必然 failed to import。
if grep -rqE "from ['\"]@deepseek-ai|require\(['\"]@deepseek-ai" "$P/staging/dshhome/node_modules/dsh-memory/lib"; then
  echo "!! 记忆插件 lib/ 仍引用 @deepseek-ai（零依赖闸门失败），中止"; exit 1
fi
MEMORY_VER=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$MEMORY_PLUGIN_SRC/package.json" | head -1)
echo "  记忆插件: dshhome/node_modules/dsh-memory v${MEMORY_VER:-?}（$(du -sh "$P/staging/dshhome/node_modules/dsh-memory" | cut -f1)）"
# 陈旧闸门：memory/ 是 G:\code\dsh-memory 的手工副本，很容易忘同步（2026-10-25 就干过：
# 主仓库已经 0.2.4，打包源还是 0.1.2，装进 APK 的老代码还硬编码着 127.0.0.1:9999）。
# 每次打包都把它喊出来，版本号肉眼可核。设 SKIP_MEMORY_VERSION_CHECK=1 可跳过。
if [ "${SKIP_MEMORY_VERSION_CHECK:-0}" != "1" ]; then
  echo "  ⚠ 确认这是最新版？对照上游仓库 G:\\code\\dsh-memory（同步用 ./sync-dsh-memory.sh）"
fi

# AGENTS.md（用户全局指令）：dsh 的 agent-instructions 从 $DSH_HOME/AGENTS.md 读（USER_GLOBAL_FILE）。
# system.md（行为准则 · 主观层）单独进包（$DSH_HOME/system.md），并在构建期拼接进 AGENTS.md ——
# 0.2.0-rc.2 内核没有独立的 system.md 加载器，且默认 standard preset 的 dsh-persona 会 shadow
# 部署级 personaPrefix（系统提示词通道进不去）；拼接是它必然被模型读到的通道。
AGENTS_SRC="$P/../../dsh-home/AGENTS.md"
SYSTEM_SRC="$P/../../dsh-home/system.md"
if [ -f "$AGENTS_SRC" ]; then
  if [ -f "$SYSTEM_SRC" ]; then
    cp "$SYSTEM_SRC" "$P/staging/dshhome/system.md"
    { cat "$AGENTS_SRC"; echo; echo "---"; echo; cat "$SYSTEM_SRC"; } > "$P/staging/dshhome/AGENTS.md"
    echo "  已注入 AGENTS.md（含拼接的 system.md，$(wc -c < "$P/staging/dshhome/AGENTS.md") 字节）+ system.md（单独进包）"
  else
    cp "$AGENTS_SRC" "$P/staging/dshhome/AGENTS.md"
    echo "  !! 未找到 dsh-home/system.md，仅注入 AGENTS.md，继续"
  fi
else
  echo "  !! 未找到 dsh-home/AGENTS.md（模型将不知道自己的能力清单），继续"
fi

# 安全检查：payload 里绝不能出现 API Key 或凭证文件
if grep -rqE "sk-[A-Za-z0-9]{20,}" "$P/staging" 2>/dev/null; then
  echo "!! 检测到 API Key 混入 payload，中止"; exit 1
fi
if [ -e "$P/staging/dshhome/.credentials.yaml" ]; then
  echo "!! 检测到 .credentials.yaml，中止"; exit 1
fi

echo "--- payload 各部分大小 ---"
du -sh "$P/staging/runtime" "$P/staging/dshroot" "$P/staging/dshhome" "$P/staging/bin"

( cd "$P/staging" && jar cMf "$P/assets/payload.zip" . )
echo "payload.zip: $(du -sh "$P/assets/payload.zip" | cut -f1)"

echo "== 1/7 资源编译 (aapt) =="
mkdir -p "$P/out/gen" "$P/out/classes" "$P/out/dex"
aapt package -f -m -J "$P/out/gen" -M "$P/AndroidManifest.xml" -S "$P/res" -I "$AJ"

echo "== 2/7 javac =="
# 解压 Shizuku API + provider + aidl 的 classes.jar 供编译和 dex
SHIZUKU_CLS="$P/out/shizuku-cls"
rm -rf "$SHIZUKU_CLS"; mkdir -p "$SHIZUKU_CLS"
for AAR in "$P/libs/shizuku-api.aar" "$P/libs/shizuku-provider.aar" "$P/libs/shizuku-aidl.aar"; do
  TMP="$P/out/$(basename "$AAR" .aar)"
  rm -rf "$TMP"; mkdir -p "$TMP"
  ( cd "$TMP" && "$JAVA/jar" xf "$AAR" classes.jar )
  ( cd "$SHIZUKU_CLS" && "$JAVA/jar" xf "$TMP/classes.jar" )
done
SHIZUKU_JARS="$P/out/shizuku-api/classes.jar${CP_SEP}$P/out/shizuku-provider/classes.jar${CP_SEP}$P/out/shizuku-aidl/classes.jar"
# sherpa-onnx Java API (AAR) + Kotlin runtime + KWS archive reader. AAR checksum is the
# official v1.13.8 release digest; native libraries are packaged under APK lib/<abi>/.
SHERPA_AAR="$P/libs/sherpa-onnx-1.13.8.aar"
SHERPA_SHA="633c24321e06b1fe79feafa03ea16cbc0f8a286641e2da3559bac91bdb13bd96"
KOTLIN_STDLIB="$P/libs/kotlin-stdlib-1.7.20.jar"
COMMONS_COMPRESS="$P/libs/commons-compress-1.28.0.jar"
COMMONS_IO="$P/libs/commons-io-2.19.0.jar"
COMMONS_LANG="$P/libs/commons-lang3-3.18.0.jar"
ANDROIDX_ANNOTATION="$P/libs/annotation-jvm-1.8.2.jar"
for DEP in "$SHERPA_AAR" "$KOTLIN_STDLIB" "$COMMONS_COMPRESS" "$COMMONS_IO" "$COMMONS_LANG" "$ANDROIDX_ANNOTATION"; do
  [ -s "$DEP" ] || { echo "!! sherpa 依赖缺失：$DEP"; exit 1; }
done
ACTUAL_SHERPA_SHA="$(sha256sum "$SHERPA_AAR" | awk '{print $1}')"
[ "$ACTUAL_SHERPA_SHA" = "$SHERPA_SHA" ] || { echo "!! sherpa AAR SHA-256 不符：$ACTUAL_SHERPA_SHA"; exit 1; }
for SPEC in \
  "$KOTLIN_STDLIB:7779ec96b9acbf92ca023858ac04543f9d2c3bdf1722425fff42f25ff3acfc9b" \
  "$COMMONS_COMPRESS:e1522945218456f3649a39bc4afd70ce4bd466221519dba7d378f2141a4642ca" \
  "$COMMONS_IO:824268919b4b62f9f40f08c54381de5993b078f58667e332d17348ae019d72b9" \
  "$COMMONS_LANG:4eeeae8d20c078abb64b015ec158add383ac581571cddc45c68f0c9ae0230720" \
  "$ANDROIDX_ANNOTATION:9aab326d9492800991854360ac248f493ce7f7c3183519309b78ace9e240f6f6"; do
  DEP="${SPEC%%:*}"; WANT="${SPEC##*:}"; GOT="$(sha256sum "$DEP" | awk '{print $1}')"
  [ "$GOT" = "$WANT" ] || { echo "!! sherpa 运行时依赖 SHA-256 不符：$DEP"; exit 1; }
done
SHERPA_OUT="$P/out/sherpa-aar"
rm -rf "$SHERPA_OUT"; mkdir -p "$SHERPA_OUT"
( cd "$SHERPA_OUT" && "$JAVA/jar" xf "$SHERPA_AAR" classes.jar jni )
SHERPA_JARS="$SHERPA_OUT/classes.jar${CP_SEP}$KOTLIN_STDLIB${CP_SEP}$COMMONS_COMPRESS${CP_SEP}$COMMONS_IO${CP_SEP}$COMMONS_LANG${CP_SEP}$ANDROIDX_ANNOTATION"
NATIVE_ROOT="$P/out/apk-native"
mkdir -p "$NATIVE_ROOT/lib"
if [ -d "$SHERPA_OUT/jni" ]; then
  for ABI_DIR in "$SHERPA_OUT"/jni/*; do
    [ -d "$ABI_DIR" ] || continue
    # Bundled Node runtime is Android arm64; avoid adding unused 32-bit/x86 runtimes
    # (the upstream AAR carries four ABIs and would more than double the APK size).
    [ "$(basename "$ABI_DIR")" = "arm64-v8a" ] || continue
    cp -a "$ABI_DIR" "$NATIVE_ROOT/lib/"
  done
fi
[ -s "$NATIVE_ROOT/lib/arm64-v8a/libsherpa-onnx-jni.so" ] || { echo "!! sherpa AAR 缺少 arm64-v8a JNI 库"; exit 1; }
echo "  sherpa-onnx 1.13.8 AAR + Kotlin 1.7.20 + KWS 解包器已就绪"
# Windows(Git Bash)：MSYS 不转换"分号分隔的 POSIX 路径列表"，javac 会整体当一条路径找不到 → 用 cygpath 转 Windows 路径
GEN_CP="$P/out/gen"
if [ "$CP_SEP" = ";" ] && command -v cygpath >/dev/null 2>&1; then
  GEN_CP="$(cygpath -w "$P/out/gen")"
  SHIZUKU_JARS="$(cygpath -w "$P/out/shizuku-api/classes.jar")${CP_SEP}$(cygpath -w "$P/out/shizuku-provider/classes.jar")${CP_SEP}$(cygpath -w "$P/out/shizuku-aidl/classes.jar")"
  SHERPA_JARS="$(cygpath -w "$SHERPA_OUT/classes.jar")${CP_SEP}$(cygpath -w "$KOTLIN_STDLIB")${CP_SEP}$(cygpath -w "$COMMONS_COMPRESS")${CP_SEP}$(cygpath -w "$COMMONS_IO")${CP_SEP}$(cygpath -w "$COMMONS_LANG")${CP_SEP}$(cygpath -w "$ANDROIDX_ANNOTATION")"
fi
# javac 必须成功：失败立即中止（曾因 javac 找不到而产出无 MainActivity 的坏 APK，安装即闪退）
# v48：vscreen 全量源码编入 APK（App 进程内嵌 Operit server，不再单独 jar 部署）
VSC_SRC="$P/src/com/deepseek/harness/vscreen"
if ! "$JAVA/javac" -encoding UTF-8 -source 1.8 -target 1.8 -bootclasspath "$AJ" \
  -classpath "$GEN_CP${CP_SEP}$SHIZUKU_JARS${CP_SEP}$SHERPA_JARS" -d "$P/out/classes" \
  "$P/src/com/deepseek/harness/MainActivity.java" "$P/src/com/deepseek/harness/ConsoleTheme.java" "$P/src/com/deepseek/harness/EngineCore.java" "$P/src/com/deepseek/harness/EngineService.java" "$P/src/com/deepseek/harness/OverlayService.java" "$P/src/com/deepseek/harness/UsageStatsHelper.java" "$P/src/com/deepseek/harness/AccessibilityService.java" "$P/src/com/deepseek/harness/VsreenBridgeService.java" "$P/src/com/deepseek/harness/LogShareProvider.java" "$P/src/com/deepseek/harness/LocalAuth.java" "$P/src/com/deepseek/harness/BrowserHost.java" "$P/src/com/deepseek/harness/BrowserService.java" "$P/src/com/deepseek/harness/BrowserIpc.java" "$P/src/com/deepseek/harness/KernelSelfCheck.java" "$P/src/com/deepseek/harness/SessionHeal.java" "$P/src/com/deepseek/harness/PayloadScript.java" "$P/src/com/deepseek/harness/SessionAdmin.java" "$P/src/com/deepseek/harness/VoiceService.java" \
  "$P/src/com/deepseek/harness/VoiceModelStore.java" \
  "$P/src/com/deepseek/harness/DshVoiceInteractionService.java" \
  "$P/src/com/deepseek/harness/DshVoiceInteractionSessionService.java" \
  "$P/src/com/deepseek/harness/DshRecognitionService.java" \
  "$P/src/com/deepseek/harness/Grant.java" \
  "$GUARD_SRC"/*.java \
  "$VSC_SRC"/*.java \
  "$P/out/gen/com/deepseek/harness/BuildInfo.java" \
  "$P/out/gen/com/deepseek/harness/R.java" \
  >"$P/out/javac.log" 2>&1; then
  echo "!! javac 编译失败，日志：$P/out/javac.log"
  tail -20 "$P/out/javac.log"
  exit 1
fi
grep -v "bootstrap class path\|warning:\|RestrictTo\|Note:\|deprecat" "$P/out/javac.log" || true
NCLASS="$(find "$P/out/classes" -name '*.class' | wc -l)"
echo "  javac 完成，class 数：$NCLASS"
[ "$NCLASS" -gt 0 ] || { echo "!! javac 产物为空，中止构建"; exit 1; }
# 构建期断言（不变量 ③）：guard 真的参与了编译 —— 不是靠"文件在磁盘上"假设。
for c in guard/Guard guard/GuardImpl guard/Decision guard/Channel guard/Consent BuildInfo; do
  [ -f "$P/out/classes/com/deepseek/harness/$c.class" ] \
    || { echo "!! 缺 class：com/deepseek/harness/$c（guard 没参与编译？）中止"; exit 1; }
done
if [ "$BUILD_FLAVOR" = "confirm" ]; then
  # confirm 的判据必须是编进 dex 的常量 "confirm"（不是运行时探测）
  grep -q '"confirm"' "$P/out/gen/com/deepseek/harness/BuildInfo.java" \
    || { echo "!! confirm 包 BuildInfo 里没有 \"confirm\" 常量，中止"; exit 1; }
fi
# 字节码级断言：编译产物里的常量池确实带着本次 flavor 的字符串
grep -aq "$BUILD_FLAVOR" "$P/out/classes/com/deepseek/harness/BuildInfo.class" \
  || { echo "!! BuildInfo.class 的常量池里没有 \"$BUILD_FLAVOR\"，中止"; exit 1; }

echo "== 3/7 d8 -> dex =="
# class 列表写入 response file（Windows 命令行 8191 字符限制，98+ 个绝对路径会超长）
CLS_RSP="$P/out/classes.rsp"
if [ "$CP_SEP" = ";" ] && command -v cygpath >/dev/null 2>&1; then
  { find "$P/out/classes" -name '*.class'; find "$SHIZUKU_CLS" -name '*.class'; printf '%s\n' "$SHERPA_OUT/classes.jar" "$KOTLIN_STDLIB" "$COMMONS_COMPRESS" "$COMMONS_IO" "$COMMONS_LANG" "$ANDROIDX_ANNOTATION"; } | cygpath -w -f - > "$CLS_RSP"
else
  { find "$P/out/classes" -name '*.class'; find "$SHIZUKU_CLS" -name '*.class'; printf '%s\n' "$SHERPA_OUT/classes.jar" "$KOTLIN_STDLIB" "$COMMONS_COMPRESS" "$COMMONS_IO" "$COMMONS_LANG" "$ANDROIDX_ANNOTATION"; } > "$CLS_RSP"
fi
"$D8" --release --lib "$AJ" --min-api 24 --output "$P/out/dex" @"$CLS_RSP" \
  || { echo "!! d8 失败"; exit 1; }
# 校验 dex 必须包含 MainActivity（防止再次产出安装即闪退的坏包）
if ! grep -aq "MainActivity" "$P/out/dex/classes.dex"; then
  echo "!! classes.dex 缺少 MainActivity，中止构建"; exit 1
fi
echo "  classes.dex 含 MainActivity，$(stat -c%s "$P/out/dex/classes.dex") bytes"

echo "== 4/7 aapt 打包 + assets =="
aapt package -f -M "$P/AndroidManifest.xml" -S "$P/res" -I "$AJ" -A "$P/assets" -0 zip -F "$P/out/unsigned.apk"
( cd "$P/out/dex" && aapt add "$P/out/unsigned.apk" classes.dex )
if [ -d "$NATIVE_ROOT/lib" ]; then
  NATIVE_FILES="$(cd "$NATIVE_ROOT" && find lib -type f -name '*.so')"
  if [ -n "$NATIVE_FILES" ]; then
    ( cd "$NATIVE_ROOT" && aapt add "$P/out/unsigned.apk" $NATIVE_FILES )
  fi
fi

echo "== 5/7 zipalign =="
zipalign -f 4 "$P/out/unsigned.apk" "$P/out/aligned.apk"

echo "== 6/7 签名 =="
[ -f "$KEY" ] || { echo "!! 缺少签名密钥 $KEY（release.jks 不入仓库，请自行准备）"; exit 1; }
"$APKSIGNER" sign --ks "$KEY" --ks-pass "pass:${KEYSTORE_PASS:?请先 export KEYSTORE_PASS=签名密码}" --ks-key-alias "${KEYSTORE_ALIAS:-dsh}" --key-pass "pass:$KEYSTORE_PASS" \
  --out "$P/DeepSeekHarness.apk" "$P/out/aligned.apk"

echo "== 7/7 校验 =="
"$APKSIGNER" verify --print-certs "$P/DeepSeekHarness.apk"
aapt dump badging "$P/DeepSeekHarness.apk" | head -8
ls -la "$P/DeepSeekHarness.apk"
echo "BUILD OK -> $P/DeepSeekHarness.apk"
