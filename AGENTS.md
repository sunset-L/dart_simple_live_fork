# Repository guidelines

## Scope and structure

This file applies to the whole repository. The repository contains four Dart projects rather than a single workspace:

- `simple_live_core`: shared live-site APIs, models, parsers, and danmaku clients.
- `simple_live_app`: Flutter client for Android, iOS, macOS, Windows, and Linux.
- `simple_live_tv_app`: Flutter client focused on Android TV.
- `simple_live_console`: command-line client built on `simple_live_core`.

The two clients and the console use `simple_live_core` through a relative path dependency. When changing a public core API, parser, model, or protocol implementation, check every consumer that is affected.

## Toolchain

- 技术栈：Dart；Flutter 手机端（Android、iOS、macOS、Windows、Linux）；Flutter TV 端；`simple_live_core` 共享库；基于 core 的 Dart 控制台。Flutter 客户端使用 GetX、Hive 和 `media_kit`。
- Flutter 项目固定使用 FVM Flutter `3.47.1`。手机端 Android 构建使用 Gradle Wrapper（Gradle `8.14`）、Android Gradle Plugin `8.11.1` 和 Kotlin Gradle Plugin `2.2.20`。
- Flutter 项目中的 Dart/Flutter 命令从相应项目目录运行；优先使用 `fvm flutter ...` / `fvm dart ...`。Core 和 console 命令分别从自己的项目目录运行。
- Each project owns its `pubspec.lock`. Keep intentional lockfile changes, but do not regenerate unrelated dependencies.
- Do not commit generated or local state from `.dart_tool/`, `.fvm/`, `build/`, IDE settings, CocoaPods, or platform ephemeral directories.

### 当前 Windows 构建环境

以下是本会话成功构建手机端 ARM64 Release APK 时实际使用的命令和路径。`.task-cache`、Android SDK、JDK 路径属于本机环境；不要把它们当成其他电脑的固定路径，也不要因此自动下载或安装工具。

- Flutter/FVM：项目 `.fvmrc` 固定为 `3.47.1`；本会话从仓库 `.task-cache\fvm` 使用该版本，并将 `.task-cache\pub-cache\bin` 和 `.task-cache\fvm\versions\3.47.1\bin` 临时加入当前 PowerShell 的 `PATH`。
- Android SDK：`D:\application\android-sdk`。
- JDK：`D:\application\jdk-17`（Java 17）。仅在需要构建 Android 时，为当前终端设置 `JAVA_HOME` 并将 JDK 的 `bin` 加入 `PATH`，不修改系统级环境变量。
- Gradle 用户缓存：本会话使用仓库 `.task-cache\gradle`，通过当前终端的 `GRADLE_USER_HOME` 指定。Gradle 本身由项目 Wrapper 管理，不另装 Gradle。

在 `simple_live_app` 或 `simple_live_tv_app` 目录执行构建前使用以下 PowerShell 环境设置。`$cacheRoot` 指本机主工作区已存在的缓存；独立 worktree 也复用该目录，不从当前 worktree 路径推导或新建另一份 `.task-cache`。源码与构建命令仍使用当前 worktree：

```powershell
$cacheRoot = 'C:\Users\kk\Desktop\work\dart_simple_live-dev\.task-cache'
$env:PATH = (Join-Path $cacheRoot 'pub-cache\bin') + ';' + (Join-Path $cacheRoot 'fvm\versions\3.47.1\bin') + ';' + $env:PATH
$env:PUB_CACHE = (Join-Path $cacheRoot 'pub-cache')
$env:FVM_CACHE_PATH = (Join-Path $cacheRoot 'fvm')
$env:FVM_USE_GIT_CACHE = 'false'
$env:JAVA_HOME = 'D:\application\jdk-17'
$env:ANDROID_HOME = 'D:\application\android-sdk'
$env:GRADLE_USER_HOME = (Join-Path $cacheRoot 'gradle')
```

工具用途和常用命令：

- `fvm flutter` / `fvm dart`：使用项目固定版本的 Flutter/Dart；`dart format` 格式化改动文件，`flutter analyze --no-pub` 静态分析，`flutter build apk` 构建 Android 包。
- Flutter/Pub 依赖：本次构建复用了已有依赖并使用 `--no-pub`，没有重新获取依赖。只有 `pubspec.yaml`、SDK 版本或依赖锁定确实改变时，才在对应 Flutter 项目运行 `fvm flutter pub get`。
- App 版本号：除非用户明确要求升级/递增版本，否则不得自行修改 `pubspec.yaml` 中的 `version`；用户要求重新构建、修复或提交本身不等于要求升版本。
- 测试：本会话按仓库策略未运行测试。除非用户明确要求，不新增或运行 Flutter/Dart/原生测试。
- Git：修改完成并验证后，只提交本次改动；默认不推送，除非用户明确要求。

### 手机端 ARM64 Release 构建、符号与交付

- 本约定仅适用于 `simple_live_app` 的 Android ARM64 Release；TV 端继续使用下节的构建规则。
- 默认使用固定 FVM Flutter `3.47.1` 和 `--split-debug-info` 分离 Dart 调试符号，不加 `--obfuscate`，不删除功能、不自行升版本。目的为减小安装包，不承诺加速、降低内存或改善稳定性。依赖未变化时继续使用 `--no-pub`。
- 符号保存在上述主工作区缓存的 `.task-cache/release-symbols/<版本>/<时间戳>-<源码短SHA>/`，版本取当前 `pubspec.yaml` 的完整 `version`（包含构建号），源码 SHA 取当前构建 worktree。每次构建使用独立目录，已存在则停止并另取新时间戳，不覆盖、清空或复用前次目录。

手机端统一构建命令（先执行上方环境设置，再从当前 worktree 的 `simple_live_app` 目录运行）：

```powershell
$versionMatches = @(Get-Content -LiteralPath 'pubspec.yaml' -Encoding UTF8 | Select-String '^version:\s*(\S+)\s*$')
if ($versionMatches.Count -ne 1) { throw '未找到唯一的 App 版本号' }
$version = $versionMatches[0].Matches[0].Groups[1].Value
$sourceCommit = (git rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0) { throw '读取当前源码提交失败' }
$sourceShortSha = (git rev-parse --short HEAD).Trim()
if ($LASTEXITCODE -ne 0) { throw '读取当前源码短 SHA 失败' }
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmssfff'
$symbolsDirectory = Join-Path $cacheRoot "release-symbols\$version\$timestamp-$sourceShortSha"
New-Item -ItemType Directory -Path $symbolsDirectory -ErrorAction Stop | Out-Null
fvm flutter build apk --release --target-platform android-arm64 --split-per-abi --no-pub "--split-debug-info=$symbolsDirectory"
if ($LASTEXITCODE -ne 0) { throw '手机端 ARM64 Release 构建失败' }
```

成功产物：`build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`。按仓库交付约定，Android 客户端相关改动构建成功后复制到 `D:\本地分享\workspace`，文件名标明版本、`arm64` 和改动内容。不要额外验证 APK 签名、架构、安装或哈希。

- 每次成功构建并交付后，确认本次独立符号目录保留 `app.android-arm64.symbols`，并以 UTF-8 写入同目录的 `build-info.json`，至少记录：完整源码 commit、源码是否有未提交改动、完整版本号、构建时间、固定 Flutter 版本、实际完整构建参数（含 `--split-debug-info` 路径）、APK 实际字节数、构建产物路径、分享副本路径及符号目录路径。未提交源码构建时须如实注明，不能把 HEAD 描述为包含全部改动的源码提交。
- 符号文件和构建记录与本次 APK 一一对应；保留历次目录用于后续排障，不提交 `.symbols`、`build-info.json` 或 `.task-cache` 等本机缓存到 Git。构建失败不能报告交付成功，也不能用前次 APK 或符号冒充本次产物。
- `--split-debug-info` 会使 Dart 堆栈需要符号化还原；即使未混淆，也应保留对应符号。取得原始堆栈后，使用同次构建的 `app.android-arm64.symbols` 还原函数名和代码位置；其他版本或其他次构建的符号不能替代，丢失会影响排障。示例（在 Flutter 项目目录使用固定 FVM 版本，替换为真实文件路径）：

```powershell
fvm flutter symbolize -i '原始堆栈.log' -d '<本次对应符号目录>\app.android-arm64.symbols'
```

### 独立 worktree 的 Android 构建准备

- 新 worktree 不包含被 Git 忽略的本地生成文件。复用原工作区缓存时，不能只复制 `.dart_tool/package_config.json` 和 `.flutter-plugins-dependencies` 就直接执行 `flutter build apk --no-pub`。
- 构建前必须确认相应 Flutter Android 项目的插件注册文件存在（手机端为 `simple_live_app/android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java`），并覆盖当前依赖中的 Android 原生插件。该文件缺失时，APK 仍可能编译成功，但插件无法注册；启动阶段的 `PackageInfo.fromPlatform()`、`Hive.initFlutter()` 等调用会失败，使 App 停在白屏。
- 优先复用原工作区已验证的生成文件及缓存，避免重新获取无关依赖。复制插件注册文件前，核对两处的 `pubspec.yaml`、`pubspec.lock` 和 `.flutter-plugins-dependencies` 一致；锁文件在 worktree 中缺失时，也应从对应来源原样补齐。依赖不一致时，不得直接套用旧注册文件，应使用固定 Flutter 版本重新生成与当前依赖匹配的文件。
- 新 worktree 的首个 Android 包，以及修复这类白屏后重新构建的包，交付前须针对性检查 APK 中确实包含 `io.flutter.plugins.GeneratedPluginRegistrant` 类。该项是插件注册完整性检查，不增加签名、架构、安装或哈希验证，也不自动运行测试。
- 编译成功只代表构建通过，不能据此声称启动或实际功能已验证。生成文件、依赖缓存和签名配置继续保持本地状态，不提交到 Git。

### TV 端 Android 构建与交付

- TV 端包名为 `com.kk.simple_live_tv`，默认只构建 ARM64（`arm64-v8a`）Release APK。仅改 TV 端时不构建手机 APK。
- 在 `simple_live_tv_app` 目录复用上面的 Windows 会话级环境设置和固定 FVM 版本。TV Release 直接读取 `simple_live_app/android/key.properties`；无需另配或复制签名文件，配置缺失时停止构建，不生成未签名 APK。GitHub Actions 同样复用手机端签名 Secrets，见 [Actions 构建说明](.github/ACTIONS.md)。

```powershell
fvm flutter build apk --release --target-platform android-arm64 --split-per-abi --no-pub
```

成功产物：`simple_live_tv_app\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`。复制到 `D:\本地分享\workspace`，文件名标明 TV、版本、`arm64` 和改动内容；不额外验证签名、架构、安装或哈希。

### Web 构建与交付

- 收到“构建 Web 端”或打包便携版的请求时，先检查已有完整 ZIP 和对应的 `portable.json`。结合清单中的 `sourceCommit`、后续提交及工作区未提交的改动，核对影响 Web 包的源码、共享依赖和构建配置。仅版本号相同不足以确认已构建，只有文档或无关平台代码变化时无需重建。
- 确认当前 Web 代码已有可用的完整包时，只提醒用户“已构建过”并结束，不重复构建、复制、解压、更新快捷方式或操作进程。用户明确要求重新构建时按要求执行，明确要求再次交付时复用已有包。没有匹配的可用包时按下方流程构建并交付。
- 日常 Web 开发使用 `npm.cmd run dev`：前端改动默认依靠 Vite 热更新；只有 Dart 后端、服务配置等改动确实需要重新加载时才重启对应开发服务。用户口中的“构建 Web 端”默认指构建可交付的 Windows 便携压缩包，执行 `npm.cmd run package:windows`；不要把它理解为只生成 `simple_live_web/dist` 的前端构建。只有用户明确说“纯前端构建”“执行 npm build”或明确需要 `dist` 时，才运行 `npm.cmd run build`。
- 仅在用户明确要求“打包 Web 便携版”或 Windows 发布包时，从 `simple_live_web` 目录运行 `npm.cmd run package:windows`。该脚本会检查 TypeScript、构建前端、校验 QuickJS DLL 与源码版本、编译可移动后端并生成完整 Windows x64 ZIP；不要在此之前单独运行 `npm.cmd run build`，也不要改用手工 Dart 编译流程。
- Web 源码按需静态检查：前端使用 `npm.cmd run check`；Dart 后端从 `simple_live_web` 目录运行 `dart analyze`。这些是静态检查，不生成 Web 构建产物。仅文档改动只核对文档并提交，不运行构建、启动服务或新增测试。
- 便携包产物位于 `simple_live_web/release`，每次构建使用带版本与 UTC 时间后缀的独立目录和 ZIP 文件名；构建目录内的完整程序目录以及 ZIP 内唯一的顶层目录固定命名为 `simple-live-web-windows-x64`，不带版本号或时间戳。该规则由项目打包脚本实现，适用于所有构建和分享，方便接收者升级时沿用相同 EXE 路径，减少托盘图标偏好因路径变化而重置。只交付完整 ZIP；不要提交 `dist`、`release`、缓存或个人数据，分享目录复制按下方本用户交付约定执行，不默认推送 Git 或发布 Release。构建成功后报告 ZIP 路径、实际体积、对应源码提交和已完成的检查。
- 仅在确认所需工具或依赖缺失时检查对应项目环境；优先复用仓库脚本、固定版本和缓存，不擅自安装工具或获取无关依赖。Web 改动不触发 Android APK 构建，除非同时修改 Android 客户端或其共享代码。

### 本用户的 Web 便携包交付约定
- 以下交付步骤仅在新构建成功或用户明确要求交付已有包时执行。由 Codex 将对应的完整 ZIP 复制一份到 `D:\本地分享\workspace`，保留构建脚本生成的原始文件名，交付时报告该副本路径和实际体积。此操作与下述桌面解压、快捷方式更新一并执行，不修改产品代码或打包脚本。
- 仅适用于本用户在 Codex 对话中要求打包 `dart_simple_live-dev` 的 Web 端：构建成功后，由 Codex 将最新完整 ZIP 解压到当前用户的 `桌面\工具`，更新桌面 `Simple Live Web.lnk`，目标为新版本的 `Simple Live Web.exe`，使用该 EXE 内置图标并设置正确工作目录。
- 本用户在 Codex 对话中要求打包 Web 便携版时，自动解压到 `桌面\工具`，直接使用 ZIP 内固定的顶层目录 `simple-live-web-windows-x64`，避免再套一层同名目录；升级版本和同版本重新打包均沿用该路径，桌面 `Simple Live Web.lnk` 的目标及工作目录同步指向该固定目录，减少 EXE 路径变化导致托盘图标收进隐藏区域的情况。完整 ZIP 文件名仍保留构建脚本生成的版本号与时间戳。自动解压和快捷方式更新属于 Codex 个人交付操作，不写入产品代码或打包脚本；ZIP 内目录命名遵循上方项目打包规则。用户仅要求更新规则时，不重新解压或迁移现有目录。
- 每次更新桌面 release 前，检查固定目录中的 `Simple Live Web.exe` 是否正在运行，并核对进程的实际可执行路径。若该 release 正在运行，先通过托盘菜单“退出 Simple Live Web”正常退出（关闭确认出现时选择“立即关闭”），等待该进程结束；替换新版并更新快捷方式后再启动新版。若更新前 release 未运行，替换和更新快捷方式后保持关闭，不主动启动。不要退出开发版或其他路径下的同名进程；不要强制结束进程。
- 新版本解压和 release 快捷方式更新成功后，只删除 `桌面\工具` 下属于本项目的旧 release 解压目录，保留最新版；清理前必须核对绝对路径与目录身份，不影响其他工具。
- 个人交付所需的解压暂存目录、旧正式版备份和快捷方式备份统一放在主工作区 `.task-cache` 的独立目录中，不在 `桌面\工具` 下创建 `.simple-live-web-install-*`、`.simple-live-web-old-*` 或 `.simple-live-web-backup-*` 等临时目录。
- 正式版替换、清单校验和快捷方式更新成功后，清理本次交付的暂存及备份；结束前同时检查 `桌面\工具` 和 `.task-cache` 中本项目历次已完成交付遗留的临时目录及一次性文件，核对绝对路径、内容身份、重解析点及运行进程后清理，包括只剩 `previous-release-shortcut.lnk` 的目录，不能只清理本次生成的目录，也不能把转移到 `.task-cache` 当作清理完成。保留固定正式版目录及其他工具、开发版文件。
- 若针对单个已核实旧 release 目录的 `Remove-Item -Recurse -Force` 在 PowerShell 启动前被执行器拦截，可在核实完整路径、目录身份、重解析点和运行进程后，使用 `[IO.Directory]::Delete($target, $true)` 做同范围删除；若实际返回 Windows 权限或占用错误，先诊断对应 ACL 或文件占用，不要改权限或强制结束进程。
- 严禁删除或修改任何带 `dev` 的开发版快捷方式，尤其是 `Simple Live dev.lnk`；release 只替换 `Simple Live Web.lnk`。
- 这是 Codex 对话中的交付操作约定，不得为此修改项目打包脚本或产品代码，也不要让其他人构建项目时自动执行这些个人操作。用户指定复用已有 release ZIP 时，不重复构建。

## Execution strategy

- 优先复用项目现有工具、已安装依赖、脚本和上述已验证环境，直接实施当前任务。
- `.task-cache` 中的一次性脚本、排查响应、录屏及截图衍生文件、临时验证包、交付暂存和旧备份，在对应任务完成、必要结果已保存或交付后及时清理；清理时一并检查已完成历史任务的同类残留，不把缓存目录作为永久存放临时产物的位置。
- 清理前核对具体目标的绝对路径、用途、重解析点及运行进程；保留 FVM/Flutter、Pub、Gradle 等可复用工具和依赖缓存、正在执行任务使用的文件、原始输入资料、尚无其他交付副本的正式产物，以及 `release-symbols` 下历次发布符号与 `build-info.json`。不得整体清空 `.task-cache`，不为清理而中断构建或开发服务。
- 需求明确、范围较小的改动，先集中读取相关代码和调用方，再合并修改。按影响范围做静态检查，避免反复读取未变的代码、核对同一份差异或重复分析。
- 手机端小改动在缓存可用、构建正常时，争取在 5～8 分钟内完成修改、验证和交付。保留必要检查，构建成功后紧接着复制 APK、保存符号和构建记录、提交本次改动，随后简要汇报结果。
- 不在每次会话开始时重复枚举全部工具、检查全部环境或搜索替代方案；从当前任务涉及的项目和命令开始。
- 只加载和使用当前任务需要的工具。只有工具不可用、调用失败或相关配置改变时，才针对故障做检查。
- 不擅自安装新工具、升级依赖或切换技术栈；缺少工具时先利用已有固定版本路径和缓存解决。
- 构建请求必须以实际执行结果判断：代码在上一次成功构建后又有修改时，先前 APK 不代表最新代码，按当前请求重新构建；当前终端工具可用时直接执行，不得仅凭对话状态推测工具不可用。只有实际工具调用被拒绝/报错时，才能报告工具不可用，并准确复述可见错误；未发起构建不能描述成构建失败。后台构建必须等待并检查最终退出状态和产物，再报告结果。

## Development conventions

- Follow the existing Dart style and the lints in each project's `analysis_options.yaml`.
- Format changed Dart files with `dart format`; avoid repository-wide formatting for a scoped change.
- Keep platform-independent live-site behavior in `simple_live_core`. Keep presentation, routing, persistence, and platform integration in the corresponding Flutter app.
- The Flutter clients use GetX for routing and dependency lookup, Hive for local persistence, and `media_kit` for playback. Extend the existing patterns unless the task explicitly calls for an architectural change.
- Preserve existing public names and stored Hive data compatibility unless a migration is included.
- Never commit credentials, signing files, account cookies, tokens, or private API responses.

## Validation

- 默认只验证代码逻辑：审查调用关系、状态流转、边界条件及受影响的调用方，并按需进行静态分析。
- 除非用户后续明确要求，不自动新增或运行测试，包括 Dart/Flutter 单元测试、Widget/UI 测试、Android 原生单元测试、集成测试、回归测试及真机交互测试；不要运行 `dart test`、`flutter test` 或 Gradle 测试任务，也不要为测试配置额外环境或改用其他测试入口。
- App 的实际使用、交互手感及功能验收由用户完成；交付时如实说明仅完成代码逻辑检查、静态分析或构建，不声称已通过 App 测试。
- `pubspec.yaml` 或 SDK 版本变化时，先获取对应项目的依赖；否则不要为检查而重新获取无关依赖。

按需执行与改动范围匹配的静态分析，不要求逐一运行所有项目：

```sh
cd simple_live_core && dart analyze
cd simple_live_console && dart analyze
cd simple_live_app && fvm flutter analyze --no-pub
cd simple_live_tv_app && fvm flutter analyze --no-pub
```

从直接修改的项目开始检查。修改 `simple_live_core` 时，同时审查受影响的客户端或控制台调用方。原生平台改动通过代码逻辑审查及必要的构建编译检查，不自动运行原生测试。只有本次改动涉及 Android 客户端代码或会影响 Android 客户端的共享代码时，才执行上方 ARM64 正式包构建与复制交付；纯文档、控制台或其他不影响 Android 客户端的改动不构建 APK。

## 用户交流与交付约定

- 用户询问、选项、操作说明、进度更新和结果说明优先使用中文；新增或调整的界面文案使用中文，第三方工具的英文输出以中文概述。
- 每次完成本地 Git 提交后，在最终回复中同时展示提交 ID（可用短 SHA）和完整提交信息（commit message）。一次任务有多个提交时，逐条列出对应的 ID 和提交信息。
- 仅当本次改动涉及 `simple_live_app` 的 Android 客户端代码，或修改了会影响该 Android 客户端的共享代码时，才为 `simple_live_app` 构建 64 位 Android 正式安装包（ARM64 / `arm64-v8a`）；纯 Web 等不影响 Android 客户端的改动不构建 APK。
- 在当前 worktree 的 `simple_live_app` 目录按“当前 Windows 构建环境”和“手机端 ARM64 Release 构建、符号与交付”执行统一命令，默认带 `--split-debug-info`，不开 `--obfuscate`，并保留同次构建的符号与记录。依赖发生变化时，先按上面的要求获取依赖并完成代码检查。
- 构建成功后，将 APK 直接复制到 `D:\本地分享\workspace`，文件名应能识别版本、架构和本次修改内容。
- 按用户要求，打包后不额外进行 APK 架构、签名、安装或哈希验证；打包前仅完成代码逻辑检查及必要的静态分析，不自动运行测试，App 测试由用户完成。
