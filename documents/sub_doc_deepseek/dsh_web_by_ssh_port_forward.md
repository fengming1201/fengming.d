# DSH 通过 SSH 本地端口转发连接虚拟机中的 Linux 开发环境

## 1. 背景与目标

DSH Web UI 默认拒绝绑定 `0.0.0.0`，这是刻意的安全设计，而不是功能缺失。

原因包括：

- DSH Web UI 本身没有内置身份验证机制，例如密码或 Token。
- DSH 背后的 Agent 可以执行 Shell 命令。
- 如果直接把 DSH 暴露到 `0.0.0.0`，同一网络内能访问该端口的人可能完全控制开发环境。
- DSH 前端部分功能依赖浏览器的“安全上下文”。浏览器通常只把 `localhost`、`127.0.0.1` 和 HTTPS 视为安全上下文。直接通过虚拟机局域网 IP 以 HTTP 访问，可能导致 `crypto.randomUUID` 等 API 不可用，进而使工作区加载、文件选择等功能异常。

本文目标：

> 在 Windows 宿主机上，通过 SSH 本地端口转发，安全访问运行在 Linux 虚拟机中的 DSH Web UI，并用于开发。

最终访问方式：

```text
Windows 浏览器访问 http://localhost:3080
        |
        | SSH 加密隧道
        v
Linux 虚拟机中的 DSH: http://127.0.0.1:3080
```

---

## 2. 推荐方案：SSH 本地端口转发

### 2.1 原理

在 Linux 虚拟机中，DSH 仍然只监听 `127.0.0.1:3080`，不暴露到局域网。

在 Windows 宿主机上执行 SSH 本地端口转发：

```bash
ssh -N -L 3080:127.0.0.1:3080 <VM_USER>@<VM_IP>
```

含义：

- 将 Windows 宿主机的 `3080` 端口转发到 Linux 虚拟机的 `127.0.0.1:3080`。
- 浏览器访问 Windows 上的 `http://localhost:3080`。
- 流量通过 SSH 加密通道进入虚拟机。
- 浏览器地址栏始终是 `localhost`，满足 DSH 前端对安全上下文的要求。

### 2.2 为什么推荐

- 不需要让 DSH 绑定 `0.0.0.0`。
- 不需要绕过 DSH 的安全限制。
- 不依赖虚拟机的局域网 IP 直接访问 Web UI。
- 浏览器地址是 `localhost`，兼容 DSH 前端 API。
- SSH 通道加密，安全性明显优于直接暴露 HTTP 端口。

---

## 3. 前置条件

### 3.1 Linux 虚拟机侧

- Linux 虚拟机已安装并配置好 DSH。
- DSH 可以在虚拟机中正常启动 Web UI。
- Linux 虚拟机已运行 SSH 服务 `sshd`。
- 你知道虚拟机的 IP 地址、SSH 用户名和认证方式。

检查 SSH 服务：

```bash
sudo systemctl status ssh
```

如果使用其他发行版，服务名可能是 `sshd`：

```bash
sudo systemctl status sshd
```

### 3.2 Windows 宿主机侧

- Windows 已安装 OpenSSH Client。
- 可以在 PowerShell 或命令提示符中执行 `ssh`。

检查：

```powershell
ssh -V
```

如果没有安装，可在 Windows 可选功能中安装 OpenSSH Client。

---

## 4. 操作步骤

### 步骤 1：在 Linux 虚拟机中启动 DSH Web 服务

add_dsh_server.md

---

### 步骤 2：在 Windows 宿主机上建立 SSH 本地端口转发

在 Windows 上打开 PowerShell 或命令提示符。

执行：

```powershell
ssh -L 3080:127.0.0.1:3080 <VM_USER>@<VM_IP>
```

请替换：

- `<VM_USER>`：Linux 虚拟机 SSH 用户名。
- `<VM_IP>`：Linux 虚拟机 IP 地址。

示例：

```powershell
ssh -L 3080:127.0.0.1:3080 lshm@192.168.137.12
```

如果希望 SSH 只做端口转发、不打开远程 Shell，可以使用 `-N`：

```powershell
ssh -N -L 3080:127.0.0.1:3080 lshm@192.168.137.12
```

说明：

- `-L`：本地端口转发。
- `-N`：不执行远程命令，只建立隧道。
- 首次连接会提示确认 SSH Host Key。请通过可信渠道核对指纹后再接受。

保持该 PowerShell 窗口打开。关闭窗口或断开 SSH 后，隧道会失效。

---

### 步骤 3：在 Windows 浏览器中访问 DSH

在 Windows 浏览器中访问：

```text
http://localhost:3080
```

如果 DSH 在虚拟机中监听的是其他端口，例如 `3081`，并且你建立的隧道是：

```powershell
ssh -N -L 3080:127.0.0.1:3081 lshm@192.168.137.12
```

则浏览器访问：

```text
http://localhost:3080
```

即：左侧是 Windows 本地端口，右侧是虚拟机内 DSH 实际端口。

---

## 5. 可选：使用 SSH Config 简化命令

如果经常连接，可以在 Windows 的 SSH 配置文件中添加入口。

配置文件路径通常为：

```text
C:\Users\<你的用户名>\.ssh\config
```

示例：

```sshconfig
Host dsh-vm
    HostName 192.168.137.12
    User lshm
    IdentityFile C:\Users\<你的用户名>\.ssh\id_ed25519
    LocalForward 3080 127.0.0.1:3080
```

之后在 Windows 上执行：

```powershell
ssh -N dsh-vm
```

浏览器仍访问：

```text
http://localhost:3080
```

---

## 6. 验证方法

### 6.1 检查隧道是否建立

在 Windows PowerShell 中执行：

```powershell
netstat -ano | findstr :3080
```

应能看到本地 `3080` 端口处于监听状态。

也可以在浏览器访问：

```text
http://localhost:3080
```

### 6.2 在 Windows 上使用 curl 验证

如果 Windows 已安装 curl：

```powershell
curl http://localhost:3080
```

如果返回 DSH 页面内容或 HTTP 响应，说明隧道基本可用。

### 6.3 在虚拟机内验证 DSH

在 Linux 虚拟机中执行：

```bash
curl http://127.0.0.1:3080
```

确认 DSH 本身在虚拟机内可访问。

---

## 7. 常见问题与排查

### 问题 1：浏览器无法打开 `http://localhost:3080`

检查：

1. Linux 虚拟机中 `dsh web` 是否仍在运行。
2. Windows 上的 SSH 隧道窗口是否仍然打开。
3. 本地端口是否被占用。

查看端口占用：

```powershell
netstat -ano | findstr :3080
```

如果被占用，可以换一个 Windows 本地端口，例如：

```powershell
ssh -N -L 3081:127.0.0.1:3080 lshm@192.168.137.12
```

然后浏览器访问：

```text
http://localhost:3081
```

---

### 问题 2：`Permission denied`

可能原因：

- SSH 用户名错误。
- 密钥未加载或路径不正确。
- Linux 虚拟机 SSH 服务未允许该用户登录。

检查 SSH 登录：

```powershell
ssh lshm@192.168.137.12
```

先确保普通 SSH 登录正常，再建立端口转发。

---

### 问题 3：`bind: Address already in use`

Windows 本地端口 `3080` 已被占用。

解决方式一：关闭占用该端口的程序。

解决方式二：改用其他本地端口：

```powershell
ssh -N -L 3081:127.0.0.1:3080 lshm@192.168.137.12
```

浏览器访问：

```text
http://localhost:3081
```

---

### 问题 4：SSH 连接成功，但浏览器页面功能异常

确认浏览器访问的是：

```text
http://localhost:3080
```

不要使用：

```text
http://192.168.137.12:3080
```

直接通过虚拟机 IP 访问 HTTP 可能不是安全上下文，导致 DSH 前端部分 API 不可用。

---

### 问题 5：首次连接提示 Host Key 确认

这是正常行为。请通过可信渠道核对虚拟机 SSH Host Key 指纹，确认无误后再输入 `yes`。

---

## 8. 安全注意事项

- 不要为了省事让 DSH 绑定 `0.0.0.0`。
- 不要把无身份验证的 DSH Web UI 暴露到局域网或公网。
- 推荐使用 SSH Key 或 ssh-agent 认证。
- 不需要时关闭 SSH 隧道窗口。
- 如果必须在局域网其他设备访问，应优先考虑带认证的反向代理或受控插件方案，并充分评估风险。

---

## 9. 备选方案简述

如果只是 Windows 宿主机访问 Linux 虚拟机中的 DSH，**SSH 本地端口转发是首选方案**。

如果确实需要从局域网其他设备访问，可考虑：

1. 使用社区反向代理插件，例如 `dsh-lan-exposure`，将暴露逻辑封装在插件中。
2. 修改 DSH profile 配置强制绑定 `0.0.0.0`。

但不推荐直接修改配置强制绑定，因为：

- DSH Web UI 无内置认证，安全风险高。
- 非 `localhost` 的 HTTP 访问可能导致前端 API 不可用。
- DSH 升级后修改可能被覆盖。
- 可能触发 Host/Origin 校验问题。

---

## 10. 最短操作清单

### Linux 虚拟机中

```bash
dsh web
```

确认监听：

```text
http://127.0.0.1:3080

有报错：



解决
```
~/.dsh/profiles/web/cordis.patch.yml
```
- id: webserver
  config:
    host: 127.0.0.1
    port: !!js ctx.webStartup.port ?? 3080
- id: ui-settings-general
  name: "@deepseek-ai/dsh-client-ui-settings-general"
  config:
    welcomeNoticeVersion: 2026-09-28.1

```

### Windows 宿主机中

```powershell
ssh -N -L 3080:127.0.0.1:3080 <VM_USER>@<VM_IP>
```

### Windows 浏览器中

```text
http://localhost:3080
```

---

## 11. 总结

DSH 拒绝绑定 `0.0.0.0` 是安全设计。推荐使用 SSH 本地端口转发：

- DSH 继续只监听虚拟机内的 `127.0.0.1`。
- Windows 通过 SSH 隧道访问。
- 浏览器使用 `localhost`，兼容 DSH 前端安全上下文要求。
- 不需要暴露 DSH 到局域网。
- 安全性和兼容性都优于直接绑定 `0.0.0.0`。