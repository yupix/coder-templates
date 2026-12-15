terraform {
  required_providers {
    # 版は固定し、.terraform.lock.hcl でハッシュも固定する。上げるときは両方を更新する
    coder = {
      source  = "coder/coder"
      version = "2.20.0"
    }
    docker = {
      source  = "kreuzwerker/docker"
      version = "4.7.0"
    }
  }
}

variable "docker_socket" {
  default     = ""
  description = "(Optional) Docker socket URI"
  type        = string
}

provider "docker" {
  host = var.docker_socket != "" ? var.docker_socket : null
}

data "coder_provisioner" "me" {}
data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

data "coder_parameter" "remote_control" {
  name         = "remote_control"
  display_name = "Claude Code Remote Control"
  description  = "起動時に ~/works/task で `claude remote-control` を tmux に立ち上げる（README の「Remote Control」を先に済ませる）"
  type         = "bool"
  default      = "false"
  mutable      = true
}

resource "coder_agent" "main" {
  arch           = data.coder_provisioner.me.arch
  os             = "linux"
  startup_script = <<-EOT
    #!/bin/bash
    set -eo pipefail

    if [ ! -f ~/.init_done ]; then
      cp -rT /etc/skel ~
      touch ~/.init_done
    fi

    # 統合テストのハーネス（testcontainers）と docker compose が使う。コンテナは privileged
    sudo sh -c 'nohup dockerd >/var/log/dockerd.log 2>&1 &'

    # Tailscale。ログイン状態はホームに残すので、1 度 tailscale up すれば次回から自動でつながる。
    # TS_AUTHKEY（ユーザーシークレット）があれば未ログインのときに自動でログインする
    mkdir -p ~/.local/share/tailscale
    sudo sh -c 'nohup tailscaled --state=/home/coder/.local/share/tailscale/tailscaled.state >/tmp/tailscaled.log 2>&1 &'
    if [ -n "$${TS_AUTHKEY:-}" ]; then
      for i in $(seq 10); do tailscale status >/dev/null 2>&1 && break; sleep 1; done
      tailscale status >/dev/null 2>&1 || sudo tailscale up --auth-key="$TS_AUTHKEY" || echo "Tailscale にログインできなかった"
    fi

    # 自己更新するツールはホームのボリュームに入れる（イメージに入れるとボリュームに隠れる）
    command -v claude >/dev/null || curl -fsSL https://claude.ai/install.sh | bash
    command -v codex >/dev/null || npm install -g @openai/codex
    command -v cursor-agent >/dev/null || curl -fsSL https://cursor.com/install | bash
    # 安定版（v0.1.7）には CLI の配布物が無く、GitHub の releases/latest ページも curl に 504 を返す。
    # nightly は API から版を探し、Linux 用の配布物がある
    command -v t3 >/dev/null || curl -fsSL https://t3.codes/install.sh | T3CODE_CHANNEL=nightly sh
    # pi（pi coding agent）。~/.pi/agent/install に入り、コマンドは ~/.local/bin に置かれる。端末が無いと確認なしで入る。更新は `pi update`
    command -v pi >/dev/null || curl -fsSL https://pi.dev/install.sh | sh || echo "pi を入れられなかった"
    # Antigravity CLI（`agy`）。~/.local/bin に入り、裏で自分を更新する。スクリプトは bash が要る
    [ -x ~/.local/bin/agy ] || curl -fsSL https://antigravity.google/cli/install.sh | bash || echo "Antigravity CLI を入れられなかった"
    # rtk（コマンドの出力を縮める CLI プロキシ）。~/.local/bin に入る。Claude Code のフックは下の ai-skill の install.sh が足す
    [ -x ~/.local/bin/rtk ] || curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh || echo "rtk を入れられなかった"

    # Rex（ターミナルのセッション管理）。--user で ~/.local/bin に入る。更新はスクリプトの再実行
    [ -x ~/.local/bin/rex ] || curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh -s -- --user || echo "Rex を入れられなかった"
    # T3 Code のサーバー（3773）。--lan で tailnet からも届く（守りはペアリングコードだけ）。
    # ペアリング情報はログか `t3 pair` で見る。systemd が無いので `t3 service install` は使えない
    cd ~/works/task 2>/dev/null || cd ~
    setsid nohup t3 serve --no-browser --lan >/tmp/t3-serve.log 2>&1 < /dev/null &
    cd ~

    # Rex のサーバー。systemd が無いので `rex server install` は使えない。起動済みなら何もしない。
    # Unix ソケットに加え、tailscaled の IP の 7297 でも待つ（手元の Rex アプリはこちらでつなぐ）。
    # この待ち受けはサーバーを起動し直すと消えるので毎回付ける。tailscaled が上がってから起動する
    for i in $(seq 10); do tailscale ip -4 >/dev/null 2>&1 && break; sleep 1; done
    ~/.local/bin/rex server start --extra-listen tailnet://:7297 || echo "Rex のサーバーを起動できなかった"
    # Claude Code / Codex の共通設定とスキル（Mac と同じもの）。clone は Coder の SSH 鍵が GitHub に登録済みであることが前提
    if [ -d ~/ai-skill ] || git clone -q git@github.com:yupix/ai-skill.git ~/ai-skill; then
      ~/ai-skill/install.sh || echo "ai-skill の install.sh が失敗した"
    else
      echo "ai-skill を clone できなかった"
    fi

    # 対話シェルで GPG の pinentry が TTY を掴めるようにする
    if [ -f ~/.bashrc ] && ! grep -qF 'export GPG_TTY=' ~/.bashrc; then
      printf '\n# GPG pinentry 用\n[ -t 0 ] && export GPG_TTY=$(tty)\n' >> ~/.bashrc
    fi

    # GPG 署名。GPG_PASSPHRASE（ユーザーシークレット）があれば起動時に gpg-agent へプリセットし、
    # 再起動後や非対話環境でもパスフレーズ入力なしで署名できるようにする
    if [ -n "$${GPG_PASSPHRASE:-}" ]; then
      mkdir -p ~/.gnupg
      chmod 700 ~/.gnupg
      touch ~/.gnupg/gpg-agent.conf
      chmod 600 ~/.gnupg/gpg-agent.conf
      if [ -s ~/.gnupg/gpg-agent.conf ] && [ -n "$(tail -c 1 ~/.gnupg/gpg-agent.conf)" ]; then
        echo >> ~/.gnupg/gpg-agent.conf
      fi
      grep -qxF 'allow-preset-passphrase' ~/.gnupg/gpg-agent.conf || echo 'allow-preset-passphrase' >> ~/.gnupg/gpg-agent.conf
      grep -qxF 'allow-loopback-pinentry' ~/.gnupg/gpg-agent.conf || echo 'allow-loopback-pinentry' >> ~/.gnupg/gpg-agent.conf
      grep -qE '^default-cache-ttl[[:space:]]' ~/.gnupg/gpg-agent.conf || echo 'default-cache-ttl 31536000' >> ~/.gnupg/gpg-agent.conf
      grep -qE '^max-cache-ttl[[:space:]]' ~/.gnupg/gpg-agent.conf || echo 'max-cache-ttl 31536000' >> ~/.gnupg/gpg-agent.conf
      gpgconf --launch gpg-agent && gpgconf --reload gpg-agent || echo "gpg-agent を起動できなかった"
      _gpg_key="$(git config --global --get user.signingkey 2>/dev/null || true)"
      if [ -n "$_gpg_key" ]; then
        _gpg_grips="$(gpg --batch --with-colons --with-keygrip --list-secret-keys "$_gpg_key" 2>/dev/null | awk -F: '$1 == "grp" { print $10 }' || true)"
      else
        _gpg_grips="$(gpg --batch --with-colons --with-keygrip --list-secret-keys 2>/dev/null | awk -F: '$1 == "grp" { print $10 }' || true)"
      fi
      for _grip in $_gpg_grips; do
        printf '%s\n' "$GPG_PASSPHRASE" | /usr/lib/gnupg/gpg-preset-passphrase --preset "$_grip" || echo "GPG パスフレーズのプリセットに失敗した（$_grip）"
      done
    fi
    %{~ if data.coder_parameter.remote_control.value == "true" }

    # clone は git-clone モジュールと並行に進むので、リポジトリができるまで待つ。
    # setup-token のトークン（CLAUDE_CODE_OAUTH_TOKEN）では Remote Control を開けないので外し、claude auth login の資格情報を使う
    tmux has-session -t rc 2>/dev/null || tmux new-session -d -s rc -c ~ \
      'until [ -d ~/works/task/.git ]; do sleep 5; done; cd ~/works/task && exec env -u CLAUDE_CODE_OAUTH_TOKEN claude remote-control --spawn worktree'
    %{~ endif }
  EOT

  # ~/.gitconfig より優先される
  env = {
    GIT_AUTHOR_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL    = data.coder_workspace_owner.me.email
    GIT_COMMITTER_NAME  = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL = data.coder_workspace_owner.me.email
  }

  metadata {
    display_name = "CPU Usage"
    key          = "0_cpu_usage"
    script       = "coder stat cpu"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "RAM Usage"
    key          = "1_ram_usage"
    script       = "coder stat mem"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "Home Disk"
    key          = "3_home_disk"
    script       = "coder stat disk --path $${HOME}"
    interval     = 60
    timeout      = 1
  }
}

# See https://registry.coder.com/modules/coder/git-clone
# Coder の SSH 鍵（coder gitssh）で認証する。鍵が GitHub に未登録なら失敗する
module "git-clone" {
  for_each = data.coder_workspace.me.start_count > 0 ? toset(["koyori-app/task", "koyori-app/ui"]) : toset([])
  source   = "registry.coder.com/coder/git-clone/coder"
  version  = "2.0.5"
  agent_id = coder_agent.main.id
  url      = "git@github.com:${each.value}.git"
  base_dir = "~/works"
}

resource "docker_image" "main" {
  name = "coder-${data.coder_workspace.me.id}"
  build {
    context = "./build"
  }
  triggers = {
    dir_sha1 = sha1(join("", [for f in fileset(path.module, "build/*") : filesha1(f)]))
  }
}

# ホーム: リポジトリ、cargo / pnpm のキャッシュ、各ツールのログイン情報
resource "docker_volume" "home_volume" {
  name = "coder-${data.coder_workspace.me.id}-home"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
}

# コンテナ内 dockerd のデータ。overlay2 はコンテナの overlay の上に置けないのでボリュームにする
resource "docker_volume" "docker_volume" {
  name = "coder-${data.coder_workspace.me.id}-docker"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
}

resource "docker_container" "workspace" {
  count    = data.coder_workspace.me.start_count
  image    = docker_image.main.name
  name     = "coder-${data.coder_workspace_owner.me.name}-${lower(data.coder_workspace.me.name)}"
  hostname = data.coder_workspace.me.name
  # アクセス URL が 127.0.0.1 のときは docker のゲートウェイを使う
  entrypoint = ["sh", "-c", replace(coder_agent.main.init_script, "/localhost|127\\.0\\.0\\.1/", "host.docker.internal")]
  env        = ["CODER_AGENT_TOKEN=${coder_agent.main.token}"]
  # コンテナ内で dockerd を動かすため
  privileged = true
  host {
    host = "host.docker.internal"
    ip   = "host-gateway"
  }
  volumes {
    container_path = "/home/coder"
    volume_name    = docker_volume.home_volume.name
    read_only      = false
  }
  volumes {
    container_path = "/var/lib/docker"
    volume_name    = docker_volume.docker_volume.name
    read_only      = false
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
}
