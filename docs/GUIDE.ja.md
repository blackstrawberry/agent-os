# agent-os — 運用ガイド

**言語:** [English](GUIDE.md) | [한국어](GUIDE.ko.md) | 日本語

一度セットアップした後は普段どおり話せばよい。プロジェクト知識は `.agent-os/` に一つだけ蓄積し、
Claude Code・Codex・ChatGPT は薄いアダプタから同じ記憶を読む。この文書は *運用方法*、
[CONCEPT.ja.md](CONCEPT.ja.md) は *なぜこの構造なのか* を説明する。

---

## 1. Host を選び、ChatGPT では目的から選ぶ

| ホスト | インストール/入口 | 継続ガイダンス | モード |
|---|---|---|---|
| Claude Code | Claude plugin, `/agent-os:init` | root `CLAUDE.md` | local full mode |
| Codex | GitHub Skill/plugin, `$agent-os` | root `AGENTS.md` | Codex/local full mode |
| ChatGPT Native | 現在の surface でインストール可能な plugin/Skill | plugin/Skill | capability 次第 |
| ChatGPT Project compatibility | `chatgpt/agent-os-chatgpt.md` + Project instructions | Project files/instructions | 制限付き compatibility mode |

ChatGPT では capability の前に **利用目的 (intent)** を分ける。

- **個人利用**: 実際に利用可能な Directory plugin → Native Skill → Project compatibility の順で最初に使える経路を選ぶ。
- **workspace/team 配布**: 権限のある admin として marketplace import が使えるかを先に確認し、使えなければ workspace policy が許可する Native Skill/plugin/Project 経路だけを使う。

その後はプラン名ではなく **実際の capability/action/authorization** を見る。GitHub/app/plugin が接続されているというだけで read/write を推測しない。成功した write action が無い限り Task/file/status/commit/push が変わったとは主張しない。

---

## 2. 全体ワークフロー

agent-os は全ての作業を重くする仕組みではない。作業規模に応じて必要な分だけ過去の文脈を取得する。

```mermaid
flowchart TD
    A[ユーザー依頼] --> B{作業規模}
    B -->|Trivial| T[そのまま回答/修正]
    B -->|Local| E[関連する過去 Error を確認]
    B -->|Broad| K[Known Risks + Task/ADR + Error を取得]

    K --> P[Task Scope / Plan]
    P --> G1{{Human Gate 1<br/>範囲と計画を承認}}
    G1 -->|修正が必要| P
    G1 -->|進める| I[実装]

    E --> I
    T --> V[必要な検証]
    I --> V[テスト / 検証 / diff]

    V --> D[Docs 同期 + 必要なら Error/ADR]
    D --> X{外部影響・不可逆操作?}
    X -->|Yes| G2{{Human Gate 2<br/>結果と影響を承認}}
    X -->|No| C[Task closeout]
    G2 -->|修正が必要| I
    G2 -->|終了| C

    C --> F[status: completed<br/>completed/ へ移動 + index/lint]
```

Gate 1 の例:

```text
agent-os 基準でこの作業をタスク化し、関連する過去記録を確認して Scope と Plan まで作って。まだ実装しないで。
```

Gate 2 の例:

```text
実装結果、検証結果、変更 diff、残っているリスクを整理して。まだ終了処理しないで。
```

---

## 3. 初回セットアップ

公開リポジトリ: **https://github.com/blackstrawberry/agent-os**

### Claude Code

```text
/plugin marketplace add blackstrawberry/agent-os
/plugin install agent-os@agent-os
/agent-os:init
```

最初の smoke:

```text
この repo を変更する前に agent-os で関連する過去記録と known risks を確認して。
```

### Codex

```text
$skill-installer install https://github.com/blackstrawberry/agent-os/tree/main/skills/agent-os
```

Codex を再起動する。新規 project では scaffold も作る。

```sh
git clone https://github.com/blackstrawberry/agent-os.git ~/.local/share/agent-os
bash ~/.local/share/agent-os/scripts/init.sh /absolute/path/to/your/project
```

既存 project の更新:

```sh
git -C ~/.local/share/agent-os pull --ff-only
bash ~/.local/share/agent-os/scripts/init.sh --update /absolute/path/to/your/project
```

Codex は初期化済み project の root `AGENTS.md` を自動的に読む。

### ChatGPT — 個人利用

現在の surface で実際に利用できる最初の経路を使う。

1. **Plugin Directory**: agent-os 自体が一覧にあり Install action がある場合だけインストールする。
2. **Native Skill**: `Plugins -> Skills -> Create -> Upload from your computer` が表示される場合、canonical `skills/agent-os/` をその surface が受け付ける形式でインストールする。
3. **Project compatibility**: native 経路が無く Projects が使える場合:
   - 新しい Project を作る
   - `chatgpt/agent-os-chatgpt.md` を upload
   - `chatgpt/PROJECT_INSTRUCTIONS.md` の内容を Project instructions にコピー
   - 必要なら GitHub/app を接続し、実際に expose された action を確認して read/write を判断する
4. **Projects も無い**: 現在の surface は unsupported。インストール済みのように装わない。

Project compatibility の初期 profile は `agent-os`, `task-scan`, `error-check`, `error-log` のみ。`agent-os-init` と `agent-os-archive` は Project 自体が shell/hooks/local scripts を提供しないため含めない。

Project smoke:

```text
この broad request に agent-os を使って。known risks と最も関連する task/ADR/error を先に確認し、検索 0 件が indexing 問題か不明なら directory/frontmatter fallback を使って。authorized write action が実際に成功していない限り repo を変更したとは言わないで。
```

### ChatGPT — workspace/team 配布

権限のある admin で `Workspace settings -> Plugins -> Add -> Import marketplace` が表示される場合:

1. Source: `https://github.com/blackstrawberry/agent-os`
2. repository root の `.agents/plugins/marketplace.json` を使うため Path は空にする。
3. marketplace を import/sync する。
4. installation policy と provider/app/action 権限は別途設定する。marketplace sync 自体は account access や write permission を付与しない。

admin でない、または import capability が無い場合は workspace policy が許可する Native Skill/plugin/Project 経路だけを使う。全て無ければ unsupported。

現在確認している OpenAI docs:
- Skills: https://help.openai.com/en/articles/20001066-skills-in-chatgpt
- Plugins: https://help.openai.com/en/articles/20001256-plugins-in-chatgpt-and-codex
- GitHub marketplace import: https://help.openai.com/en/articles/20001504-importing-and-syncing-plugin-marketplaces-from-github
- Projects: https://help.openai.com/en/articles/10169521-projects-in-chatgpt

製品 UI/policy は変わり得るため、プラン名を routing key として hard-code しない。

### Shell から直接初期化

```sh
bash /path/to/agent-os/scripts/init.sh [--no-eval] /path/to/project
bash /path/to/agent-os/scripts/init.sh --update /path/to/project
```

`init.sh` は `.agent-os/`, root `CLAUDE.md`, root `AGENTS.md` を一つの canonical protocol から作る。`--update` は marker 外のユーザーテキストを保持し、malformed marker は partial write 前に中断する。 ローカルで修正した script は `KEPT` として上書きしない（`--force` で上書き）。手でマージするまでリリースの修正は入らない。

その後、実 repo scan から Source of Truth を作り、実際の失敗から eval set を作成し、`git config core.hooksPath .agent-os/scripts/hooks` を設定し、新しい machine で portability を実行し、`.agent-os/vocab.txt` に project/domain の別名を追加する。

---

## 4. Broad 作業の運用

変更前に `07_known-risks.md` を読み、関連 Task/ADR と過去 Error を探す。shell mode では:

```sh
sh .agent-os/scripts/rank.sh -q "<request words>" -f "<paths>" -n 8
```

上位3件まで開く。shell が無ければ repository tool で task/error/ADR frontmatter を検索し、file path/root cause の一致を優先する。検索 0 件が indexing 問題か区別できなければ E0011 の known-directory + filename/frontmatter/path fallback を使う。

writable host は `.agent-os/prompts/tasks/NN_slug.md` を実際に作る。write action が無い host は正確な path/frontmatter/body を提示するが、書き込んだとは言わない。

実装後、writable mode は docs sync → 必要なら Error/ADR → `status: completed` → `completed/` 移動を行う。non-writable mode は同じ closeout 変更案を提示する。

---

## 5. 何がどの Skill を呼ぶか

| 言い方 | 動くもの |
|---|---|
| 「この repo で agent-os を使って」 | `agent-os` |
| 「タスク化 / 前にやった?」 | `task-scan` |
| 「このミスは前にも?」 | `error-check` |
| 「今のミスを記録」 | `error-log` |
| 「agent-os を初期化/更新」 | `agent-os-init` (Claude: `/agent-os:init`) — local capability が必要 |
| 「cold memory を整理」 | `agent-os-archive` (Claude: `/agent-os:archive`) — local capability が必要 |
| 「Claude のメモリにだけあるこのリポジトリの教訓は？」 | Claude のみ: `/agent-os:harvest` — リポジトリの記録にない feedback メモリを一覧にし、昇格させるものは人が選ぶ |

---

## 6. Capability mode

**Full mode** — shell + writable files。script/hook/task lifecycle をそのまま実行する。

**Repository mode** — repository tool はあるが shell は無い。現在実際に expose・authorization された read/write action だけを使い、実行できない script の結果を捏造しない。

**Read-only mode** — search/read のみ。関連記憶を限定的に取得し、正確な edit を準備する。file/status/commit/push が変わったとは言わない。

**Project compatibility mode** — Project files/instructions で同じ bounded-memory workflow を route する。shell/hooks/local scripts/repository mutation は別途接続された tool が実際に提供する場合だけ使える。Native Skill parity は主張しない。

---

## 7. メモリ保守

`agent-os-health.sh` は read-only。止まった commit gate（`core.hooksPath` 未設定、hook のモード 100644）、stale index、古い indexer が落とした複数行 frontmatter 値、cold memory budget、recurrence 3+ の未昇格、長期 open Task、over-pinning、empty eval set、prompt budget drift を確認する。durable lesson を先に昇格してから archive する。

---

## 8. 配布検証

```sh
sh scripts/host-adapter-test.sh
sh scripts/chatgpt-project-test.sh
```

`host-adapter-test.sh` は Task 26 の Claude/Codex baseline を守る: protocol/template drift、plugin name/version、convention hook behavior、Skill metadata、fresh init/update migration、fail-closed host file handling。

`chatgpt-project-test.sh` は Task 27 を検証する: explicit Project allowlist、local-only Skill 除外、deterministic rebuild、tracked artifact drift、public version/source provenance、byte/token budget、private lab leakage、capability guardrail、missing-Skill fail-closed。

`portability-test.sh` は shell/awk/locale portability gate。public release は CORE build 前に二つの distribution fixture を両方実行する。

---

## 9. コマンドガード (Claude Code)

**いつ.** 一つのコマンドに結びついた `tooling` ・ `env` の落とし穴が繰り返され(例: `aws` を `--profile` なしで実行する)、その Error 文書が `recurrence` 2〜3 に達したとき。プロトコルは 3 で機械的ゲートを作れと言う — コマンドに対するゲートがこれである。コマンドに結びつかない落とし穴にはテストかコミットゲートが合う。

**どうやって.**
1. [`examples/command-guard.sh`](examples/command-guard.sh) をプロジェクトの `.claude/hooks/command-guard.sh` にコピーし、三つの値を決める。`GUARD_CMD`(コマンド)、`GUARD_REQUIRE`(必要な語。`--profile x` と `--profile=x` のどちらも合う)、`GUARD_WHY`(理由。`07_known-risks.md` の項目名を入れる — ブロックされたときにモデルが読む文がこれである)。
2. [`examples/command-guard.settings.json`](examples/command-guard.settings.json) を `.claude/settings.json` にマージする。ファイルが既にあれば上書きせず、`hooks.PreToolUse` に項目を足す。`if` は同じコマンドにする(`Bash(aws *)`)。リポジトリで作業する全員がガードを受け取れるよう、二つのファイルをコミットする。
3. 二度確認し、スクリプトを直すたびにまた確認する。セッションにそのコマンドをフラグなしで実行させると、ツール結果に `command-guard: …` が出てコマンドは実行されないはずである。フラグを付ければ実行されるはずである。

ガードは POSIX `sh` と `awk` 一つ — `jq` ・ `node` は要らない。フックの stdin JSON から `tool_input.command` を取り出し、exit 2 でブロックする。Claude Code は stderr の一行をモデルに見せる。コマンドはコマンドが始まる位置(行頭、`;` `&&` `|` `(` の後、`VAR=値` の後、パス付きでも、`sudo` ・ `env` ・ `time` ・ `timeout` ・ `xargs` ・ `nohup` ・ `exec` ・ `command` ・ `nice` の後)で探し、引数として出たもの(`echo aws`)は無視し、`#` コメントは捨てる。対象コマンドが複数回出れば、すべてがその語を持つ必要がある。

**コスト.** `if` が他の呼び出しを無料にする。計測した Windows PC 一台で、一致しない呼び出しは `if` ありで 21〜28 ms、なしで 861〜919 ms だった(ガードのプロセスを起動しなかった)。一致する呼び出しは `sh` + `awk` 一回分を払う(その PC で約 0.4 秒)。

**限界**(agent-os タスク 42 で計測、Claude Code 2.1.346):
- フラグを落とすモデルを捕まえるもので、セキュリティ境界ではない。取り消せないコマンドは権限(permissions)でも拒否するか、コミット・デプロイ時点で検査する。
- `if` が見逃す形がある。`bash -c "aws …"` と絶対パス(`/usr/bin/aws …`)はガードを起動せず、コマンドは実行された。Claude Code が分割できないコマンド(`$(…)` ・ バッククォート)は、無関係なコマンドでもガードを起動する — コストだけがかかる。
- ガードが失敗すると、たいてい開く。タイムアウト・exit 1 ではコマンドが実行され、Git Bash でパスを誤ったときも実行された(bash は 127 で終わる)。`sh` が dash の環境(Debian ・ Ubuntu)では、ガードのファイルがないか文法エラーがあると `sh` が 2 で終わり、一致する呼び出しをすべてブロックする — 三つの値にシングルクォートを入れない。`"onFailure": "block"`(Claude Code 2.1.295 以上)なら閉じるが、その場合フックがタイムアウトするたびに正常なコマンドもブロックされる — フックのタイムアウトが多いマシンではその代償を検討する。現場のガード一つは約 1,700 回の呼び出し中 2 回タイムアウトし、2 回ともコマンドは実行された。
- ガード自身の解析は、シェル予約語の後のコマンド(`do aws …` ・ `then aws …`)、バッククォートと引用符付きの `"$(…)"` の中、値を取るラッパーのオプションの後(`sudo -u admin aws …`)、先頭のリダイレクトの後(`>/dev/null aws …`)を見逃す。heredoc の行もコマンドとして読むので、そのコマンドに触れる heredoc はブロックされることがある。数百 KB の入力はタイムアウトを超えることがあり、そのときコマンドは実行される。フラグの代わりに環境変数でプロファイルを渡す呼び出し(`AWS_PROFILE=dev aws …`)はブロックする — その形を許すならルールを直す。壊れた入力ならコマンドを実行させる。
- `GUARD_CMD` はコマンド名だけを見る。`npm` の呼び出しをすべて守らずに `npm run deploy` だけを選ぶことはできない。
- `if` には権限ルールを一つだけ入れられる。PowerShell ツールにはハンドラーを別に置く(`PowerShell(aws *)`)。ガードの解析はシェル文法でしか確認していない。
- Claude Code 専用。Codex で同じことをする方法は確認していない。

---

## 10. チートシート

| 項目 | 意味 |
|---|---|
| `agent-os` | 共通 protocol/router Skill |
| `task-scan` | prior Task/ADR + Task lifecycle |
| `error-check` | 作業前の過去 Error 確認 |
| `error-log` | Error/recurrence の構造化記録 |
| `agent-os-init` / `agent-os-archive` | local-capability init/maintenance |
| `CLAUDE.md` / `AGENTS.md` | canonical protocol の Claude/Codex view |
| `chatgpt/agent-os-chatgpt.md` | generated ready-to-upload Project bundle |
| `chatgpt/PROJECT_INSTRUCTIONS.md` | generated Project bootstrap |
| `.agent-os/docs/` | verified Source of Truth |
| `rank.sh` | bounded relevance retrieval |
| `host-adapter-test.sh` | Claude/Codex distribution gate |
| `chatgpt-project-test.sh` | ChatGPT Project distribution gate |
| `docs/examples/command-guard.*` | PreToolUse コマンドガードの例(§9) |

設計理由は [CONCEPT.ja.md](CONCEPT.ja.md) を参照。
