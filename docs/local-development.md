# 本地 macOS 开发

当前工作区从旧机器完整迁回，包含未推送提交和未提交内容。日常检查、编译和 IPA 封包在本地进行；功能完成并验证后再集中推送。脚本不 checkout、不提交、不 push、不触发 Actions，也不上传产物。

## 已安装工具与位置

| 工具 | 本机版本 / 位置 |
| --- | --- |
| Go | 1.27.4，满足 `sapbridge/go.mod` 的 1.27.1 要求 |
| gomobile / gobind | 对齐 `go.mod` 的 `golang.org/x/mobile v0.0.0-20261011034528-197770444867`，位于 `~/go/bin` |
| CMake | 4.5.0，上游 universal 发行包 |
| XcodeGen | 2.48.0，上游发行包，含 `share/xcodegen` 设置资源 |
| SwiftLint | 0.65.1，与 `.github/workflows/lint.yml` 一致 |
| Node / npm | 24.22.3 / 11.19.1，用于已有 commitlint / Husky |
| pkg-config | pkgconf 3.0.11 |
| libplist / OpenSSL | 2.8.1 / 4.1.0，供本机 ldid 编译和运行 |
| ldid | 已从 `opa334/ldid v2.1.5-procursus5` 编译为本机 x86_64，沿用 CI 的四处 OpenSSL const 兼容补丁 |
| 宿主 Unicorn | Homebrew 2.1.4，用于单独授权的宿主实验；不会链接进 iOS 包 |
| ripgrep / GitHub CLI | 15.2.0 / 2.105.0 |
| Xcode | 26.6（17F113），iPhoneOS SDK 26.5；doctor 已通过 |

独立发行包安装在 `~/.local/share/dlipa-toolchain`，通过 `~/.local/bin` 使用；Homebrew 原有软件保留。`~/.zprofile` 已加入 `~/.local/bin` 与 `~/go/bin`。当前终端也可执行：

```bash
source scripts/local-macos-env.sh
```

`gomobile init` 会自行安装新版 gobind，因此如果重新运行过 init，应随后按 `go.mod` 版本重新安装 gobind，避免工具和模块漂移。`gomobile version` 在这种模块安装方式下可能显示 unknown；使用 `go version -m ~/go/bin/gomobile` 和 `go version -m ~/go/bin/gobind` 核对真实版本。

## 首次准备 Xcode

从 Apple Developer 下载完整的 **Xcode 26.6**，解压到 `/Applications/Xcode.app` 或 `/Applications/Xcode_26.6.app`。下载登录和系统管理员密码由用户在自己的界面输入，不写入仓库或聊天。首次打开 Xcode，接受许可并安装 iOS 平台组件；本项目构建真机 arm64 包，不需要下载 iOS 模拟器运行时。

此版本选择依据是 Apple 的 Xcode SDK / 系统兼容表：macOS 26.x 可运行，deployment target 和设备支持仍覆盖 iOS 15。已有 CI 固定的 Xcode 16 只是历史构建环境，不应为了照搬路径强装到当前系统。

本机当前安装位置已改为 `/Applications/Xcode.app`，入口和系统 `xcode-select -p` 均已识别新位置。此前 local-1001 / local-1002 的日志使用 `~/Downloads/Xcode.app`，该路径保留为脚本的最后回退选项。移动后无需改项目路径；SDK 路径改变会重新生成相关本地缓存。

命令行构建由 xcodebuild、clang、Swift 和 gomobile 等工具完成，不要求 Xcode 界面打开或位于前台。首次许可和平台组件需先准备完成；模拟器 UI 回归另由 simctl / XCTest 启动测试实例。

入口优先识别上述两个标准安装位置；也可单次指定其它完整 Xcode：

```bash
DEVELOPER_DIR=/Applications/YourXcode.app/Contents/Developer bash scripts/build-local-ios.sh doctor
```

如果 doctor 报许可或首次初始化尚未完成，先打开 Xcode 完成提示；不要把系统密码交给 agent。

## 日常命令

```bash
# 检查所有构建工具、完整 Xcode 和 iPhoneOS SDK；有缺项返回非零。
bash scripts/build-local-ios.sh doctor

# iOS 15 API、本地化资源、SwiftLint、Go vet / 非联网测试、commitlint。
bash scripts/build-local-ios.sh check

# 固定 aarch64 TCI → Go 桥 → Swift app → ldid 封包 → 本地 IPA。
bash scripts/build-local-ios.sh build
```

`check` 对全部 Go 包执行本机 vet / 非联网测试，并额外用 Linux/amd64 目标执行 vet，覆盖 macOS 会忽略的 Linux 探测程序。它只编译检查这些命令，不运行探测程序或 TestLive 测试，不对 Apple 账号发起请求，也不会下载或打包 Apple SAP 二进制。它不能替代完整 iOS 编译或 iPhone 真机验证。

部分旧脚本带 CRLF。入口在 `scripts/` 下建立短暂 LF 副本，执行后只删除该副本；原工作文件保持不变。SwiftLint 使用显式 SourceKit 工具链路径，避免 Command Line Tools 自动定位被跳过。

## 构建与产物

本地生成物放在已忽略的 `build/local-ios/` 和 `app/build/ios/`。XcodeGen 项目和 Go framework 也已加入忽略规则。旧的 `build/dl-ipa/` 设备日志、私有笔记和其它本地产物不清理。

TCI 固定使用 `scripts/build-unicorn-ios.sh` 中的 fork、commit 和 `UNICORN_ARCH=aarch64`。不要拿宿主机的普通 Unicorn JIT 动态库代替 iOS TCI 静态库。TCI 和 Go framework 按源码与工具链摘要复用，Swift 构建复用 DerivedData；日常不执行 clean。

本地版本计数从 1001 开始，保存在 `build/local-ios/build-number`，可通过 `BUILD_NUMBER` 显式覆盖。IPA 包含 commit、本地构建号、构建时间、dirty 状态和源码摘要，避免未提交修改构建出的包被误认成远端 commit 的干净构建。产物文件名为：

```text
build/local-ios/DLiPARebuild-local-<构建号>-<二进制摘要>.ipa
```

链接标志通过 `gomobile bind` 的单次环境传入，不执行 `go env -w CGO_LDFLAGS`，避免污染宿主 Go 工具或其它项目。

## 修改应用图标

当前打包使用 `Resources/` 中已编译的 Assets.car 和独立 AppIcon PNG。更换图标时运行：

```bash
source scripts/local-macos-env.sh
python3 scripts/prepare-app-icons.py
bash scripts/build-local-ios.sh build
```

prepare 默认使用 AppIcon.appiconset 内的 1024px 源图，也可传入新素材路径。它生成 18 个槽位的源图、用 actool 编译 CAR 并核对图标声明，再更新实际进包的资源；只在改图标时运行，不放进每次普通编译。原始蓝色素材仍保留在 `build/archive/legacy-workspace/icon/`。详情见 `docs/knowledge/04-evidence/icon-update-local-1003.md`。

## 维护界面翻译

语言文件统一放在 `app/DLiPARebuild/Localization/<语言>.lproj/Localizable.strings`。XcodeGen 将同名表生成为本地化资源组，Xcode 仍打包到 `.app` 根目录下的 `<语言>.lproj/`；不要把 `Localization` 改成整体复制的文件夹引用。

SwiftUI 通过 `@Environment(\.appLocalization)` 读取当前语言；动态文案使用 `localization.format` 保留占位参数。设置里的「跟随系统」是默认值，根据设备首选语言匹配可用资源，没有匹配时使用英语。手动选择立即应用并保存在本机，不改变账号或 App Store 区域，也不改变 iOS 系统弹窗的语言。

新增语言时同步更新 `AppLanguage` 和 `app/project.yml` 的 `knownRegions`；新增界面文案时逐语言补齐同名 key。`python3 scripts/check-localizations.py` 会检查各语言的 key 和格式参数，也是本地 `check` 的一部分。

## 当前验证边界

2026-11-21，`bash scripts/build-local-ios.sh check` 已通过，安装完整 Xcode 后再次通过，日志分别为本地忽略文件 `build/local-setup/local-check.log` 和 `build/local-ios/logs/check.log`。SwiftLint 有 warning，没有 error。XcodeGen 已生成工程。固定 fork 的 TCI 宿主构建和 `scripts/tci-smoke.c` 已执行通过，`build/local-setup/tci-smoke.log` 记录 `PASS aarch64 executed, x0=42`。

ldid 已在本机 Mach-O 上验证 `-S`、`-I`、`LC_CODE_SIGNATURE`、CodeDirectory 和 entitlements 读回。它的默认模式是 CI 所用的 pseudo-sign；macOS 的完整 designated requirement 验证不会因此变成有效开发者签名，不把该宿主测试当成 TrollStore 安装通过。

当前 doctor 已通过，`build/local-ios/logs/doctor.log` 记录 Xcode 26.6（17F113）及 iPhoneOS SDK 26.5。`build/local-setup/doctor.log` 是安装完整 Xcode 之前的历史失败记录。完整 iPhoneOS 编译和新 IPA 的真机验证仍分别以实际成功日志为准，不能由 doctor 或 lint 通过推断。

首个完整本地构建 `local-1001` 已成功：`build/local-ios/logs/build-20261120T201232Z.log:890` 记录 `BUILD SUCCEEDED`，`:898` 记录 IPA 路径。产物为 `build/local-ios/DLiPARebuild-local-1001-ea2d93f6.ipa`，约 28.3 MB。ZIP CRC、19 项资源 SHA-256、ARM64 / iOS 15.0 目标、entitlements 和 Unicorn 导出符号均已检查；验证摘要在 `build/local-ios/verification/DLiPARebuild-local-1001-ea2d93f6/summary.json`。该包尚未在 iPhone 上安装运行。

这次修复了原 CI 构建脚本在 Intel 宿主上的交叉编译问题：上游直接调用编译器探测宏，且 QEMU 在 Darwin 上会通过 sysctl 猜成 x86_64。现在仅 iOS 分支使用带 target / sysroot 的 clang 包装器，并给 QEMU 显式传入 `--cpu=aarch64`；宿主构建、fork pin 和 TCI 设置不变。详细判据见 `docs/knowledge/04-evidence/local-build-1001.md`。

后续 UI 修复包 `local-1002` 已完成编译与静态校验，独立模拟器的共享等待窗 / 仓库直达 3 项测试通过。产物为 `build/local-ios/DLiPARebuild-local-1002-c1db55d9.ipa`；详细范围和 iOS 15 真机待验证边界见 `docs/knowledge/04-evidence/ui-wait-alerts-local-1002.md`。

蓝色图标包 `local-1003` 已用 Applications 中的 Xcode 成功构建，产物为 `build/local-ios/DLiPARebuild-local-1003-38939f06.ipa`。实际进包的 CAR / PNG、180px 解码像素和模拟器桌面预览已核对；仍保留上一轮 UI 修复，iOS 15 真机外观待复核。

本地化包 `local-1006` 已构建并核对 14 种语言的进包位置与内容。产物为 `build/local-ios/DLiPARebuild-local-1006-dd05caff.ipa`；验证记录见 `docs/knowledge/04-evidence/localization-local-1006.md`。该具体 IPA 的设备状态仍是“未测试”；2026-11-25 用户报告 iPhone 7 Plus 上的最新构建已完成登录、版本查询、下载和安装，但尚未确认对应 BuildID，见 `docs/knowledge/04-evidence/iphone7-plus-report-2026-11-25.md`。

从 `local-1007` 开始，本地 IPA 会在 `Payload/DLiPARebuild.app/BuildID.txt` 同时记录 Xcode 版本/Build、iPhoneOS SDK、Go、gomobile 和 gobind 模块版本。BuildID 让拿到 IPA 后即可追溯关键构建工具链；源码摘要、commit 和 dirty 状态仍用于区分本地工作树内容。

`local-1007` 首次包含这些工具链字段，构建与 ZIP 完整性检查通过。IPA 为 `build/local-ios/DLiPARebuild-local-1007-2d9c0c43.ipa`，SHA-256 为 `f8d8bfd0ab62cb41d88c3e7aeeac8ca1d3a241b68651457d65df6b74e1a37e77`；BuildID 显示 Xcode 26.6（17F113）、iPhoneOS SDK 26.5、Go 1.27.4 和 gomobile/gobind 同一 `golang.org/x/mobile` 版本。该包尚未做真机回归，验证记录见 `docs/knowledge/04-evidence/local-build-1007.md`。

安装来源为 Apple、Kitware/CMake、yonaskolb/XcodeGen、realm/SwiftLint、Node.js、pkgconf、libimobiledevice/libplist、opa334/ldid 的官方发行包或源码。下载和安装过程记录保存在本地 `build/local-setup/`，不上传到 GitHub Actions。
