# ezssh

一键为 Linux VPS 写入 SSH 公钥，实现本机免密登录的极简脚本。

---

## 一、在 VPS 上安装公钥

登录目标 VPS 后，按需执行以下任一部署命令即可自动安装对应公钥：

### 部署脚本 1（`sshscript.sh`）

```bash
# curl（推荐）
curl -fsSL https://raw.githubusercontent.com/maker857/ezssh/main/sshscript.sh | bash

# wget
wget -qO- https://raw.githubusercontent.com/maker857/ezssh/main/sshscript.sh | bash
```

### 部署脚本 2（`sshscript2.sh`）

```bash
# curl（推荐）
curl -fsSL https://raw.githubusercontent.com/maker857/ezssh/main/sshscript2.sh | bash

# wget
wget -qO- https://raw.githubusercontent.com/maker857/ezssh/main/sshscript2.sh | bash
```

执行成功后会输出 `SSH public key installed successfully.`。

### 脚本说明

- 自动创建 `~/.ssh` 目录并将权限设为 `700`。
- 将公钥追加写入当前用户的 `~/.ssh/authorized_keys`（若已存在相同公钥则自动跳过，不会重复写入）。
- 自动将 `~/.ssh/authorized_keys` 权限设为 `600`。
- 公钥会写入**当前执行用户**的家目录（`~`）。如果要为 `root` 配置免密登录，请先切换到 `root` 用户（如 `sudo -i`）后再执行。

---

## 二、在本地电脑配置私钥

将与公钥配对的私钥文件 `id_ed25519`（建议连同 `id_ed25519.pub` 一起）放到本机 `.ssh` 目录：

- **Windows**：`C:\Users\<用户名>\.ssh\`
- **Linux / macOS**：`~/.ssh/`

### 1. 设置私钥权限

OpenSSH 要求私钥文件仅允许当前用户访问，否则连接时会报错 `Permissions are too open`。

- **Windows (PowerShell)**：
  ```powershell
  icacls "$env:USERPROFILE\.ssh\id_ed25519" /inheritance:r /grant:r "$($env:USERNAME):F"
  ```
- **Linux / macOS**：
  ```bash
  chmod 700 ~/.ssh
  chmod 600 ~/.ssh/id_ed25519
  ```

### 2. 连接测试

使用默认文件名 `id_ed25519` 时，OpenSSH 会自动识别，直接连接即可：

```bash
ssh root@<VPS_IP>
```

如果本机已有其他 `id_ed25519` 不想覆盖，可将私钥改名（例如 `id_ed25519_ezssh`），通过以下两种方式之一使用：

- **方式一：命令行指定私钥**
  ```bash
  ssh -i ~/.ssh/id_ed25519_ezssh root@<VPS_IP>
  ```

- **方式二：写入 `~/.ssh/config`（推荐）**
  ```sshconfig
  Host my-vps
    HostName <VPS_IP>
    User root
    Port 22
    IdentityFile ~/.ssh/id_ed25519_ezssh
  ```
  配置后直接运行 `ssh my-vps` 即可登录。

---

## 三、常见问题排查

### 1. 仍然提示输入密码

在本地加上 `-v` 查看详细连接日志，确认是否尝试了正确的私钥：

```bash
ssh -v root@<VPS_IP>
```

如果私钥已被客户端发送但 VPS 拒绝认证，请检查 VPS 上的 `/etc/ssh/sshd_config`（以及 `/etc/ssh/sshd_config.d/*.conf`）确保包含以下配置：

```text
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
```

若使用 `root` 登录，还需确认 `PermitRootLogin` 为 `prohibit-password`（允许密钥登录）。修改后校验并重载 SSH 服务：

```bash
sudo sshd -t && (sudo systemctl reload sshd || sudo systemctl reload ssh)
```

### 2. （可选）VPS 禁用密码登录

> **注意**：务必先在新终端窗口验证**免密登录成功**，并且保持当前已登录会话不关闭，再执行此操作，以免被锁在服务器外。

编辑 `/etc/ssh/sshd_config`（同时检查 `/etc/ssh/sshd_config.d/` 下是否有覆盖配置），设置：

```text
PasswordAuthentication no
```

校验配置并重载服务：

```bash
sudo sshd -t && (sudo systemctl reload sshd || sudo systemctl reload ssh)
```

---

## 四、更换公钥

如需更换公钥，编辑对应脚本（[sshscript.sh](./sshscript.sh) 或 [sshscript2.sh](./sshscript2.sh)）中的 `PUB_KEY="..."` 并提交即可。

> **安全提示**：切勿将私钥（`id_ed25519`）提交到公开仓库，仅可存放公钥（`id_ed25519.pub` 中的内容）。
