从你的输出可以确认两点关键信息：

1. `dsh` 是 nvm 管理的 Node 包，真实路径是 `/home/lshm/.nvm/versions/node/v24.19.0/bin/dsh`，它是个软链接，指向 `bin.js`。
2. `bin.js` 的 shebang 大概率是 `#!/usr/bin/env node`。这意味着 systemd 启动它时，**PATH 里必须有 node 所在的目录**，否则会报 `env: 'node': No such file or directory`。

因此不能简单照搬 `/usr/bin/dsh`，需要显式指定路径并补全 `PATH`。另外，由于 dsh 装在用户 home 下，**用户级 systemd 服务**比系统级更合适。


### 🛡️ 方案：wrapper 脚本 + 加载 nvm（对 Node 升级更健壮）

如果不想每次升级 Node 都改 systemd 文件，可以用一个 wrapper 脚本，让它自己 source nvm 再执行 dsh。

**1. 创建 wrapper 脚本** `~/.local/bin/dsh-web-wrapper.sh`：

```bash
#!/usr/bin/env bash
set -euo pipefail

# 加载 nvm
export NVM_DIR="$HOME/.nvm"
# shellcheck source=/dev/null
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"

# 如果希望固定某个版本，取消下面这行注释并改成你的版本
# nvm use 24 >/dev/null

exec dsh web --no-open --host 127.0.0.1 --port 3080
```

赋可执行权限：

```bash
chmod +x ~/.local/bin/dsh-web-wrapper.sh
```

**2. 服务文件** `~/.config/systemd/user/dsh-web.service`：

```ini
[Unit]
Description=DeepSeek Harness Web UI (user, nvm wrapper)
After=network.target

[Service]
Type=simple
WorkingDirectory=/home/lshm
ExecStart=/home/lshm/.local/bin/dsh-web-wrapper.sh
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
```

启用方式同上：

```bash
systemctl --user daemon-reload

systemctl --user enable --now dsh-web

systemctl --user status --now dsh-web

systemctl --user restart dsh-web

systemctl --user stop --now dsh-web
```

这个方案里，`nvm.sh` 会自己把对应版本的 node bin 加到 PATH，所以 Node 升级后只需保证 `dsh` 仍在新版本里安装过即可，不用改 systemd 文件。

---

### ⚠️ 用户级 systemd 的两个必查点

**1. 确认 `systemctl --user` 能正常工作**

如果提示 `Failed to connect to bus`，说明当前会话没有用户级 systemd 实例。先检查：

```bash
echo $XDG_RUNTIME_DIR
loginctl show-user lshm | grep Linger
```

**2. 开启 linger，让服务在未登录时也运行**

用户级服务默认在用户**登录会话结束后停止**。如果你希望它像系统服务一样常驻（比如 SSH 断开后 dsh 仍在跑），执行：

```bash
sudo loginctl enable-linger lshm
```

确认：

```bash
loginctl show-user lshm | grep Linger
# 应输出 Linger=yes
```

不开 linger 的话，你一退出 SSH，dsh 服务就会跟着停。

---

### 🔍 启动后验证

```bash
# 看状态
systemctl --user status dsh-web

# 看日志（重点看有没有 node 找不到、权限、端口占用）
journalctl --user -u dsh-web -f

# 确认只监听回环
ss -lntp | grep 3080
# 期望看到 127.0.0.1:3080，而不是 0.0.0.0:3080 或 *:3080
```

如果日志里出现 `env: 'node': No such file or directory`，说明 `PATH` 没配好，回到方案一补全 `Environment=PATH=...`，或改用方案二的 wrapper。

---

### 💎 建议

- **长期**：，避免每次 `nvm install` 新版本后 systemd 服务失效。
- 无论哪种，都别忘了 `loginctl enable-linger lshm`，否则 SSH 一断服务就停。

配置好之后，再配合你之前的 SSH 本地端口转发：

```powershell
ssh -L 3080:127.0.0.1:3080 lshm@<VM_IP>
```

Windows 浏览器访问 `http://127.0.0.1:3080/?token=iAA8kYgc3qDBbkqq7Yd39hiNicd0u_YCydqfdWyQL6g` 即可，全程 dsh 只监听虚拟机内的 `127.0.0.1`。