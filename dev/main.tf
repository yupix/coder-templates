terraform {
  required_providers {
    coder = {
      source = "coder/coder"
    }
    docker = {
      source = "kreuzwerker/docker"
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
    command -v superset >/dev/null || curl -fsSL https://paradev.com/cli/install.sh | sh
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
    # Unix ソケットだけで待ち、手元からは `rex -S ssh://main.coder` で SSH 越しにつなぐ
    ~/.local/bin/rex server start || echo "Rex のサーバーを起動できなかった"
    # Claude Code / Codex の共通設定とスキル（Mac と同じもの）。clone は Coder の SSH 鍵が GitHub に登録済みであることが前提
    if [ -d ~/ai-skill ] || git clone -q git@github.com:yupix/ai-skill.git ~/ai-skill; then
      ~/ai-skill/install.sh || echo "ai-skill の install.sh が失敗した"
    else
      echo "ai-skill を clone できなかった"
    fi

    # Paradev はホストの id を /etc/machine-id から作る。コンテナのものは起動ごとに変わる（空）ので、
    # ホームに 1 度だけ作った値を置き直し、id が変わらないようにする
    [ -s ~/.local/share/machine-id ] || tr -d - < /proc/sys/kernel/random/uuid > ~/.local/share/machine-id
    sudo cp ~/.local/share/machine-id /etc/machine-id

    # superset auth login 済み（または SUPERSET_API_KEY あり）なら、このワークスペースを Paradev のホストとして起動する
    if superset auth whoami >/dev/null 2>&1; then
      superset start --daemon --auto-update || echo "Paradev のホストを起動できなかった"
    fi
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
