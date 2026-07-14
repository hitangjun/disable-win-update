# Disable Windows 11 Update

Windows 11 永久关闭系统更新 — 组合方案 PowerShell 脚本。

通过注册表策略、服务禁用、任务计划禁用、防火墙出站规则、WaaSMedicSvc 自愈服务加固、守护任务等多层手段组合关闭 Windows 11 自动更新，同时提供一键恢复功能。

## 功能概览

| 层级 | 手段 | 说明 |
|------|------|------|
| 注册表策略 | `NoAutoUpdate=1`、`UseWUServer=1`（指向 127.0.0.1） | 从策略层面禁用自动更新检测与下载 |
| 服务禁用 | `wuauserv`、`UsoSvc`、`WaaSMedicSvc` → Disabled | 停止并禁用三大核心更新服务 |
| 任务计划 | 禁用 `\Microsoft\Windows\WindowsUpdate\` 和 `\UpdateOrchestrator\` 下的任务 | 阻止计划触发更新检测 |
| 防火墙规则 | 出站阻止 `UsoClient.exe`、`wuauclt.exe`、`wusa.exe` 及 `wuauserv` 服务 | 网络层面切断更新下载通道 |
| 自愈服务加固 | 替换 `WaaSMedicSvc` 的 `ImagePath` 和 `ServiceDll`（原始值备份到注册表） | 绕过服务管理器保护，阻止自愈服务复活 |
| 守护任务 | `Win11UpdateGuard`：开机启动 + 每 5 分钟检查 | 定时巡逻，自动重新禁用被系统复活的服务 |
| 缓存清理 | 清空 `SoftwareDistribution\Download` 和 `DataStore` | 删除已下载的更新文件 |

## 使用方法

### 1. 下载脚本

```powershell
git clone https://github.com/hitangjun/disable-win-update.git
cd disable-win-update
```

### 2. 以管理员身份运行

**必须以管理员权限运行！**

方法一：右键 PowerShell →「以管理员身份运行」，然后：

```powershell
Set-ExecutionPolicy Bypass -Scope Process
.\Disable-Win11Update.ps1
```

方法二：直接通过命令行提权运行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Disable-Win11Update.ps1
```

### 3. 菜单操作

```
============================================
  Windows 11 系统更新管理工具 v4
============================================

  [1] 关闭系统更新（组合方案）
  [2] 恢复系统更新（还原所有设置）
  [3] 查看当前更新状态
  [0] 退出

请选择操作 (0-3):
```

- 输入 `1`：执行关闭更新的全部 8 个步骤
- 输入 `2`：一键恢复所有设置（还原注册表、服务、任务计划、防火墙规则、WaaSMedicSvc 路径、删除守护任务）
- 输入 `3`：查看当前更新相关组件的状态

## 脚本执行流程

### 关闭更新（选 1）

```
步骤 1/8  修改注册表 — 禁用自动更新
步骤 2/8  禁用 Windows Update 相关服务
步骤 3/8  禁用任务计划中的更新任务
步骤 4/8  添加防火墙出站规则
步骤 5/8  阻止 wuauserv 服务出站连接
步骤 6/8  清除已下载的更新缓存
步骤 7/8  加固 WaaSMedicSvc 自愈服务
步骤 8/8  创建守护任务计划（开机启动 + 每 5 分钟巡逻）
```

### 恢复更新（选 2）

```
步骤 1/6  恢复注册表设置
步骤 2/6  恢复 Windows Update 相关服务
步骤 3/6  恢复任务计划
步骤 4/6  删除防火墙出站阻止规则
步骤 5/6  删除守护任务和守护脚本
步骤 6/6  触发更新检测
```

## 守护任务说明

关闭更新后，脚本会创建一个名为 `Win11UpdateGuard` 的计划任务：

- **触发器**：系统启动时（延迟 30 秒）+ 每 5 分钟重复
- **运行身份**：SYSTEM（最高权限）
- **作用**：检查 `wuauserv`、`UsoSvc`、`WaaSMedicSvc` 是否被系统重新启用，如发现则自动重新禁用

恢复更新时，守护任务会被自动删除。

## 日志

每次运行脚本都会在同目录下生成操作日志：

```
Win11UpdateManager_20260714_153012.log
```

## 系统要求

- Windows 11（Build 22000+）
- PowerShell 5.1（系统自带，无需额外安装）
- 管理员权限

## ⚠️ 安全提醒

- 关闭 Windows 更新意味着系统不会收到安全补丁，存在被已知漏洞攻击的风险
- 建议仅在以下场景使用：测试环境、离线工作站、需要稳定不被打断的生产环境
- 如需恢复，随时运行脚本选择 `[2]` 即可完整还原
- 建议定期手动检查并安装重要的安全补丁

## 技术细节

### WaaSMedicSvc 加固原理

`WaaSMedicSvc`（Windows Update Medic Service）是微软设计的"自愈服务"，会检测并修复被禁用的 Windows Update 组件。常规的 `Set-Service -StartupType Disabled` 对它无效，因为服务管理器对其有特殊保护。

本脚本通过以下方式绕过保护：

1. 直接修改注册表 `HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc` 的 `Start` 值为 `4`（禁用）
2. 清空 `FailureActions` 属性，防止服务失败后自动重启
3. 替换 `ImagePath` 为不存在的路径（原始值备份到 `ImagePathBackup`）
4. 替换 `ServiceDll` 为不存在的路径（原始值备份到 `ServiceDllBackup`）

恢复时从注册表备份中还原原始值。

### 兼容性

- 脚本使用 UTF-8 with BOM 编码，兼容 PowerShell 5.1
- 不使用 `??` 运算符等 PowerShell 7+ 语法
- 对不存在的服务、文件、注册表项均有容错处理

## 许可

MIT License
