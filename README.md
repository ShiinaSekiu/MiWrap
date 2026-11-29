# MiWrap

MiWrap 使用 Android wrap 机制和一个小型 Java 引导器，为已 root 的 MIUI / HyperOS 设备提供应用进程内操作。当前功能是通过安全中心自身的 Provider 开启 `security_adb_install_enable`，无需安装辅助 APK，也不直接编辑安全中心的 SharedPreferences 文件。

这是一个针对特定系统配置的实验性工具，需要设备所有者主动授予 root。仅修改「USB 安装」布尔值，安装时的逐次确认、锁屏限制等仍由系统处理。

**验证状态：** 已在 ARM64、Android 16 / SDK 36、HyperOS 3 上完成 `--check` 与 `--enable`（含 false → true 写入）实机验证，attach、Provider 写入与服务清理均通过。这是单台设备、单一 ROM 的结果；其他 ROM、32 位设备与故障恢复尚未实测。完整记录见 [VALIDATION.md](VALIDATION.md)。

## 使用

先按下文[构建与测试](#构建与测试)生成 `dist`，或解压分发 ZIP 并进入其中的 `MiWrap` 目录。将 `dist` 中的文件放在手机的同一个目录，例如 `/data/local/tmp/MiWrap`，然后运行：

```sh
adb push dist/. /data/local/tmp/MiWrap/
adb shell chmod -R go-w /data/local/tmp/MiWrap
adb shell su -c 'sh /data/local/tmp/MiWrap/enable.sh'
```

Windows PowerShell 可使用：

```powershell
adb push dist/. /data/local/tmp/MiWrap/
adb shell chmod -R go-w /data/local/tmp/MiWrap
adb shell "su -c 'sh /data/local/tmp/MiWrap/enable.sh'"
```

Git Bash 调用 Windows 版 `adb` 时，远端路径可能被 MSYS 自动转换，可给该命令设置 `MSYS_NO_PATHCONV=1`。需要先在手机端允许 shell 的 root 请求。

默认行为是：读取状态；若已经开启则直接返回；否则启动引导器，执行 `SET true`，在引导器和控制端各自读回验证，最后撤销临时 wrap 并停止本次启动的服务。

| 参数 | 行为 |
| --- | --- |
| `--enable` | 默认操作；仅当开关未开启时执行写入 |
| `--status` | 通过 Provider 读取当前值 |
| `--check` | 实际启动引导器，检查正常应用初始化和 Provider 读取；不执行 SET |
| `--verify-write` | 即使已经开启，也通过引导器执行一次 `SET true` |
| `--cleanup` | 恢复已退出控制端留下的清理流程；不调用 Provider、不改开关 |
| `--help` | 显示用法 |

`--check` 是完整的启动测试，会暂时设置 wrap 并启动服务，不是无副作用的静态预检。正常使用直接运行默认命令即可。

## 包名与进程

| 项目 | 名称 |
| --- | --- |
| Java 命名空间 | `moe.sekiu.usbinstall` |
| 引导入口类 | `moe.sekiu.usbinstall.Bootstrap` |
| Android 应用包名 | 无独立 APK，因此没有本工具的 applicationId |
| 系统启动的目标应用 | `com.miui.securitycenter` |
| 目标进程 | `com.miui.securitycenter:ui` |

Java 命名空间无需与安全中心相同。Provider 看到的调用者身份来自正常应用启动时 AMS 的进程登记，不能靠给 Java 类改包名获得。

## 工作原理

这版安全中心在写入该开关时，会用 Binder 调用者的 PID 查询 AMS 中登记的应用包名。因此，单独将命令切换为 UID 1000，并不能取得安全中心的应用身份。

控制端为当前没有运行的 `com.miui.securitycenter:ui` 设置临时 wrap，并请求启动 `GameBoosterTelecomManager`。WrapperInit 回传实际进程 PID，Java 引导器在同一进程中继续原始 `ActivityThread.main`，保留 startSeq 等参数，让应用按正常流程 attach、bindApplication 和进入主消息循环。

后台工作线程等待真实 Application 和主线程初始化栅栏，确认 UID 1000 和应用包名，然后使用 Application 的 ContentResolver 调用 `com.miui.securitycenter.remoteprovider`。操作完成后回传结果，应用主线程继续正常运行。

控制端随后撤销自己设置的 wrap、停止本次启动的服务，并通过 `dumpsys activity services` 确认服务记录已消失。它不会 force-stop 整个安全中心。

只运行 `Content.main` 的旧原型没有完成应用 attach，可能使 AMS 留下约 20 分钟的 pending 服务记录。当前引导器补全了正常启动生命周期。若应用在 attach 之前崩溃或 ROM 不支持该启动方式，仍可能出现 pending；工具会报告 `CLEANUP_PENDING`，不会把它记为完整成功。

## 适用范围

当前固定配置为：

- 主用户 `0`，安全中心 UID `1000`。
- 包名 `com.miui.securitycenter`。
- 服务 `com.miui.gamebooster.service.GameBoosterTelecomManager`。
- 服务进程 `com.miui.securitycenter:ui`。
- Provider 协议 `callPreference` / `GET` / `SET`，boolean 类型 `1`。
- 设置键 `security_adb_install_enable`。

运行前检查目标组件、进程、服务记录和 wrap 状态。已有 `:ui` 进程、已有服务记录、已有 wrap 或不匹配的组件配置都会使工具退出，不会先杀进程再重试。工具内部的目录锁可以阻止自身多实例并发，但不能阻止系统或其他 root 工具同时启动组件；操作期间应避免打开使用该进程的侧边栏、游戏工具等功能。

应用初始化和服务生命周期会执行 ROM 自带代码。本工具并非只在一个完全隔离的辅助进程中读写文件。

D8 设置的最低 API 为 26，**这仅表示 DEX 的构建目标，不代表 Android 8–17 或所有 MIUI / HyperOS 已验证兼容**。目前实机验证环境是 ARM64、Android 16 / SDK 36、HyperOS 3。既有 root 注入模块若错误地拦截所有 `app_process`，也可能干扰正常启动；本工具不配置或修复这些模块。

Android 可以在服务停止后保留正常缓存的 `:ui` 进程；这与 pending 服务记录不同。该情况下，后续完整探测会被运行中进程检查拒绝。默认 `--enable` 在开关已经开启时仍会直接返回成功。工具不自动杀掉缓存或活动进程。

## 清理与异常中断

正常退出、INT、HUP 和 TERM 会执行清理。控制端只清除仍与本次值一致的 wrap，取消尚未开始的 Provider 操作，并停止本次服务。写入已经发出时，取消不等于撤销写入；错误或超时后可用 `--status` 核对当前值。

工作文件位于安全中心私有目录中的 `.uip.XXXXXXXX`，锁记录位于 `/data/local/tmp/.MiWrap.lock`。JAR 和包装脚本由 root 拥有且对目标应用只读；输出目录仅对 system UID 开放。本工具不使用 `rm -rf` 扫描清理目录。

SIGKILL、断电或清理失败可能留下记录。控制端已经退出后，可运行：

```sh
su -c 'sh /data/local/tmp/MiWrap/enable.sh --cleanup'
```

恢复操作要求：锁目录由 root 拥有、原控制端 PID 已不存在、工作目录属于本工具且不是符号链接、当前 wrap 为空或仍为本次值。只有存在本工具的服务启动记录时，才会请求停止服务。恢复过程中不调用 Provider，也不会把已开启的开关改回 false。

以下情况会拒绝自动恢复，需要检查具体记录：

- 原 PID 仍存在；即使它可能是 PID 复用，也先保留资源。
- wrap 已被另一个操作修改。
- 所有权、目录类型、锁或工作目录记录损坏。
- 上一次恢复本身被强制终止，留下 `recovery` 互斥目录。
- 存在服务记录，却缺少本工具的服务启动记录。

`--cleanup` 仅处理锁中记录的工作目录，不会搜索和删除任意旧 `.uip.*` 目录。若启动在 attach 之前失败，清理可能仍报告 pending；需等待系统取消该记录或按设备自己的恢复方式处理。不要据此删除其他应用数据或强停整个安全中心。

## 退出状态

| 退出码 | 含义 |
| --- | --- |
| `0` | 所请求操作成功，清理成功或无需清理 |
| `1` | 启动、引导器、Provider 或独立读回失败 |
| `2` | 参数、环境、占用状态或恢复前置条件不满足 |
| `4` | 操作本身成功，但清理未全部完成 |
| `130` / `143` | 收到中断 / 终止信号，已尝试清理 |

如果操作原本已失败，随后清理也失败，会保留原错误退出码并额外打印清理提示。判断结果时应同时查看退出码与 `CLEANUP` / `CLEANUP_PENDING` 输出。`RESULT=ok` 在清理前打印，单独出现它不代表整条命令已完整成功。

## 构建与测试

需要 PowerShell 7.4+、JDK 11 或更高、Android SDK Platform 36 和 Build Tools 36.0.0。无需 Python、Gradle、NDK 或第三方 PowerShell 模块。Windows 自带的 Windows PowerShell 5.1 不适用。

在项目目录运行：

```powershell
pwsh -NoProfile -File ./build.ps1 -Sdk /path/to/Android/Sdk
```

如果已经在 PowerShell 7 中，也可以直接执行 `./build.ps1 -Sdk /path/to/Android/Sdk`。设置 `ANDROID_SDK_ROOT` 或 `ANDROID_HOME` 后可省略 `-Sdk`；`JAVA_HOME` 或 PATH 用于定位 JDK。

构建脚本用 `javac --release 8` 编译，再用 D8 生成包含 `classes.dex` 的 `bootstrap.jar`。产物为 `dist/enable.sh`、`dist/wrapper.sh`、`dist/bootstrap.jar` 与 `dist/manifest.json`。manifest 记录源码相对路径与 SHA-256，不包含 SDK 的个人绝对路径。自定义 `-Api` 或 `-BuildTools` 只改变构建选择，不增加设备兼容性保证。

运行本地测试：

```powershell
pwsh -NoProfile -File ./tests/run.ps1
```

测试使用 PowerShell 7 和 Bash，无需 Pester 或其他测试框架。Windows 需安装 Git Bash；Linux 使用系统 Bash。控制端测试通过替身命令模拟 Android，检查正常读写、已有配置保护、清理失败及遗留记录恢复；不连接手机。它们不能替代对实际 MIUI Provider、SELinux 与应用启动行为的实机验证。

GitHub Actions 会在 Ubuntu 和 Windows 上运行这些替身测试，再在 macOS 上构建分发包。CI 不连接设备，不能验证真实 Provider 写入；运行结果见 Actions 页面。

## 目录与分发

```text
src/moe/sekiu/usbinstall/Bootstrap.java       Java 引导器
device/enable.sh                             设备端控制脚本
device/wrapper.sh                            WrapperInit 包装脚本
build.ps1                                    PowerShell 编译与打包
tests/                                       不连接设备的替身测试
.github/workflows/ci.yml                      测试与构建流程
```

生成可分发的 ZIP：

```powershell
pwsh -NoProfile -File ./build.ps1 -Sdk /path/to/Android/Sdk -Package
```

输出 `release/MiWrap.zip` 和 `release/SHA256SUMS`。ZIP 使用明确的文件列表，只包含 `dist` 的四个文件、README、验证记录和许可证；不扫描整个工作目录。解压后可直接按本文的使用步骤上传 `dist`。

CI 会把 ZIP 和校验文件保存为本次构建的 artifact；正式 Release 由维护者手动发布。工具仍处于实验阶段，仅在单台设备 / ROM 上验证过，跨设备兼容性没有保证。

## 许可证

Copyright (C) 2026 ShiinaSekiu

源码与构建脚本以 [GNU AGPL v3.0 或更高版本](LICENSE)（`AGPL-3.0-or-later`）开源。

本项目与 Xiaomi / MIUI / HyperOS 无隶属关系。
