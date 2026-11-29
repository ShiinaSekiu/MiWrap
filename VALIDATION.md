# MiWrap 验证记录

记录日期：2026-11-29。Java 包名 `moe.sekiu.usbinstall`。以下为当前版本的构建、本地测试与实机验证结果。

| 项目 | 状态 | 环境或边界 |
| --- | --- | --- |
| 编译与 D8 转换 | 通过（无警告） | Windows、JDK 21、SDK 36、Build Tools 36.0.0 |
| 控制端测试 | 11 组通过 | PowerShell 调度本地 Android 命令替身，含参数化子场景 |
| wrapper 测试 | 4 组通过 | PowerShell 调度参数捕获与回退测试，含参数化子场景 |
| shell 语法 | 通过 | `bash -n` |
| 实机 `--check` | 通过 | ARM64、Android 16 / SDK 36、HyperOS 3 |
| 实机 `--enable`（false → true 写入） | 通过 | 同上；`BEFORE=false AFTER=true`，attach 与服务清理正常 |
| SIGKILL 后 `--cleanup` | 仅模拟验证 | 尚未进行设备故障恢复测试 |
| 其他 ROM / 32 位设备 | 尚未实测 | 最低 DEX API 26 不等于兼容性保证 |

## 实机结果

在 ARM64、Android 16 / SDK 36、HyperOS 3 上，先执行只读 `--check`，再执行 `--enable` 完成 false → true 写入，退出码均为 0。输出摘录（PID 已省略）：

```text
# --check（不写入）
USB_INSTALL=true
RESULT=ok MODE=check BEFORE=true AFTER=true ... ATTACHED=true
CLEANUP: 服务记录已清除。

# --enable（false → true）
USB_INSTALL=false
RESULT=ok MODE=write BEFORE=false AFTER=true ... ATTACHED=true
CLEANUP: 服务记录已清除。
```

验证覆盖 wrapper 转发、同一 PID 内的正常 ActivityThread 初始化、真实 Application Context 的 Provider GET 与 SET、控制端独立读回，以及正常服务清理。每次运行后另经独立检查：wrap 属性为空，目标服务查询为 `(nothing)`，锁目录与 `.uip.*` 工作目录无残留，运行中创建的 `:ui` 进程由系统正常回收。

写入方向通过 `--enable` 注入完成；禁用方向（SET false）root 可直接调用 Provider，无需注入——这与该 ROM 只对「开启」设限一致。

正常路径成功不代表 attach 之前崩溃也能立即清除 pending；故障恢复路径目前仅由本地替身测试覆盖，尚未在设备上触发。

## 产物哈希

当前 `enable.sh`、`wrapper.sh`、`bootstrap.jar` 的 SHA-256 及其与源码的对应关系，记录在构建生成的 `dist/manifest.json` 中，分发包内一并附带。构建过程无警告：`javac` 以 `--release 8` 编译（过时选项提示用 `-Xlint:-options` 抑制），Bootstrap 中一处过时的 `Bundle` API 用 `@SuppressWarnings` 就地标注。

## 本地测试覆盖

入口为 `tests/run.ps1`，使用 PowerShell 7 和 Bash，无需 Pester 或其他第三方模块。控制端与 wrapper 共 15 组测试，含参数化子场景。

控制端测试使用替身命令，不访问手机，覆盖：

- 只读状态查询、已开启时直接返回，以及模拟 false → true 写入。
- 非 root、Provider 无有效结果、已有目标进程、已有 wrap 或组件不符时拒绝执行。
- `--check` 不修改模拟布尔值；启动失败和引导器错误后仍执行清理。
- stopservice 返回非零但服务记录已消失时，按实际状态判定成功。
- pending 或外部 wrap 改动时保留恢复记录，不假报完整成功、不覆盖他人配置。
- 无锁时恢复命令无操作；原控制端退出后恢复自己的资源清理，不调用 Provider。
- 拒绝存活的锁所有者、外部 wrap、越界目录和没有所属启动记录的服务。

wrapper 测试覆盖：

- 逐项保留 VM 参数、空格、特殊字符、空参数和 ActivityThread 的 startSeq 等尾部参数。
- 仅在 app_process 别名指向原 ABI 二进制时使用别名。
- token 缺失、非法或超长，mode 非法，入口不支持，以及 WrapperInit 数字字段非法时回退原命令。

这些替身测试不能替代设备 mksh、SELinux、实际应用生命周期和真实 Provider 写入的验证。CI 运行结果见 GitHub Actions。
