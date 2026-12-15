# Coder テンプレート（個人の開発環境）

yupix が普段の開発に使うワークスペース（Docker）。koyori-app/task と koyori-app/ui を開発できる環境に、
Tailscale・T3 Code・ai-skill などの個人の道具を足してある。koyori を開発できる最低限の環境は
koyori-app/task の `coder/` にある。Coder のホストで Docker が動いていれば使える。

```bash
coder templates push dev -d dev
```

## 入っているもの

| 場所 | 中身 |
|---|---|
| イメージ（`build/Dockerfile`） | Rust（rustfmt / clippy）、cargo-nextest、cargo-hakari、mold、Node、pnpm（corepack）、ripgrep、gh、jq、psql、tmux、Docker（compose / buildx）、Tailscale、Python 3 と uv、Noto CJK フォント、Playwright の Chromium が要る OS のライブラリ、CodexBar の CLI（`codexbar`。Claude と Codex の使用率）、forgejo-cli（`fj`。Forgejo の PR・issue など） |
| ホーム（初回起動時に `main.tf` の `startup_script` が入れる） | Claude Code、Codex、Cursor CLI（`cursor-agent`）、T3 Code（`t3`）、pi（`pi`）、Antigravity CLI（`agy`）、rtk、Rex（`rex`） |
| ホーム（`git-clone` モジュールが入れる） | リポジトリ（`~/works/task`・`~/works/ui`）。既にあれば何もしない |
| ホーム（`startup_script` が毎回の起動で入れる） | ai-skill（`~/ai-skill`）を clone して `install.sh` を実行する。Claude Code・Codex の共通の指示とスキルがリンクされ、Claude Code の Bash を rtk 経由に書き換えるフックが無ければ足される |

ホーム（`/home/coder`）と Docker のデータはボリュームに残り、ワークスペースを止めても消えない。
それ以外はイメージを作り直すと元に戻る。

Rust と Node の版は `build/Dockerfile` の `ARG` で決めている。`rust-toolchain.toml` と
`.node-version` を上げたら合わせる。

## 初回にやること

1. Coder の SSH 公開鍵（`coder publickey`）を GitHub に登録する。登録前に起動すると clone が失敗するので、登録後にワークスペースを再起動する
2. `claude` を起動してログインし、Codex は `codex login --device-auth`、Cursor CLI は `cursor-agent login` でログインする（Codex は ChatGPT の契約。ログイン情報はホームに残る）。Claude Code は、手元で `claude setup-token` を実行して作ったトークンを Coder のユーザーシークレットに登録しておくと、新しいワークスペースでもログイン済みになる（登録した本人のワークスペースにだけ入る。動いているワークスペースには再起動後に反映される）
   ```bash
   echo -n "<トークン>" | coder secret create claude-token --env CLAUDE_CODE_OAUTH_TOKEN
   ```
3. Tailscale は `sudo tailscale up` でログインする。状態はホームに残り、次回の起動から自動でつながる。認証キーをユーザーシークレットで渡しておけば、最初から自動でログインする
   ```bash
   echo -n "<tskey-auth-…>" | coder secret create tailscale-key --env TS_AUTHKEY
   ```
4. Forgejo を CLI で操作するなら、Forgejo で発行したアクセストークンを `fj -H code.koyori.app auth add-token` に標準入力で渡す（`auth login` はブラウザを開くのでワークスペースでは使いにくい。ログイン情報はホームに残る）
5. コミットに署名するなら GPG 鍵を取り込み、`git config --global user.signingkey <フィンガープリント>` と `commit.gpgsign true`（必要なら `tag.gpgsign true`）を設定する。パスフレーズ付きの鍵をワークスペース起動時に自動解錠したい場合は、パスフレーズを Coder のユーザーシークレットに登録しておく（起動時に `gpg-agent` へプリセットされ、再起動後も入力不要になる）
   ```bash
   echo -n "<パスフレーズ>" | coder secret create gpg-passphrase --env GPG_PASSPHRASE
   ```

## Remote Control

パラメーター「Claude Code Remote Control」をオンにすると、起動のたびに `~/works/task` で
`claude remote-control --spawn worktree` を tmux のセッション `rc` に立ち上げる（既にあれば何もしない）。
claude.ai/code や Claude のプロジェクトから、ssh せずにこのワークスペースでセッションを動かせる。

ユーザーシークレットの `CLAUDE_CODE_OAUTH_TOKEN`（`claude setup-token` のトークン）では Remote Control を開けない。
最初に一度だけ次を済ませる（資格情報と確認の結果はホームに残る）。ログインしていないと tmux のセッションも消える。

1. ワークスペースで `env -u CLAUDE_CODE_OAUTH_TOKEN claude auth login` を実行し、claude.ai のアカウントでログインする
2. ワークスペースを再起動し、`tmux attach -t rc` で信頼と Enable Remote Control の確認に `y` で答えて、Ctrl-b d で抜ける

止めるときは `tmux kill-session -t rc`。パラメーターをオフにすると次の起動から立ち上げない。

## 注意

- コンテナは `privileged` で動く。統合テストのハーネス（testcontainers）と `docker compose` のために、コンテナの中で dockerd を動かしているため。信頼できる利用者だけに使わせること
- T3 Code は nightly を入れている（安定版には CLI の配布物がまだ無い）。起動時に `t3 serve --lan` が 3773 で立ち上がる（ログは `/tmp/t3-serve.log`）。Tailscale にログイン済みなら tailnet から `http://<ワークスペースの Tailscale 名>:3773` で開ける。守りはペアリングコードだけなので、コードは `t3 pair` で出して他のデバイスに入れる。`t3 connect` の「Service not installed」は systemd が無いためで、問題ない
- Rex は起動時に `rex server start --extra-listen tailnet://:7297` でサーバーが立ち上がる（Unix ソケットと、Tailscale の IP の 7297 で待つ）。手元の Rex アプリは `http://<Tailscale のホスト名>:7297` で、CLI は `rex -S ssh://<ホスト>` でもつなげる。systemd が無いので `rex server install` は使えない
- 開発サーバー（3000 / 3400）は `coder port-forward <workspace> --tcp 3000:3000` か、ダッシュボードのポート転送で開く
