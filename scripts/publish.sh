#!/usr/bin/env bash
set -euo pipefail

# Psst! 标准化同步与发版入口脚本
# 用法：
#   ./scripts/publish.sh sync [--dry-run] [-m "提交说明"]
#   ./scripts/publish.sh release patch [--dry-run]
#   ./scripts/publish.sh release X.Y.Z [--dry-run]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION_FILE="$PROJECT_DIR/version.env"
TARGET_REPO="zalelew/psst"
DEFAULT_BRANCH="main"

usage() {
  cat <<'EOF'
Psst! 标准化源码同步与发版脚本

用法:
  ./scripts/publish.sh sync [--dry-run] [-m "<commit message>"]
      运行单元测试，核验工作区仅含授权文件且无敏感泄露，提交并推送到远端默认分支（不打标签）。

  ./scripts/publish.sh release patch [--dry-run]
      按远端最新正式版自动递增补丁版本号与构建号，更新 version.env，验证并推送，
      确认默认分支已包含版本提交后，对该提交打附注标签 vX.Y.Z 并推送以触发自动发版。

  ./scripts/publish.sh release X.Y.Z [--dry-run]
      按指定语义化版本 X.Y.Z 发布（首发可沿用当前有效版本；拒绝占用、降版或非法格式）。

选项:
  --dry-run    仅演练校验流程并输出拟执行动作，不修改文件、不提交、不推送、不打标签。
  -m <msg>     为 sync 指定自定义提交说明。
  -h, --help   显示本帮助信息。
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

info() {
  echo "==> $*"
}

if [[ $# -eq 0 ]]; then
  usage
  exit 0
fi

SUBCMD="$1"
shift

DRY_RUN=0
COMMIT_MSG=""
RELEASE_TARGET=""

case "$SUBCMD" in
  -h|--help|help)
    usage
    exit 0
    ;;
  sync)
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        -m)
          [[ $# -ge 2 ]] || die "-m 需要提供提交说明"
          COMMIT_MSG="$2"
          shift 2
          ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1" ;;
      esac
    done
    ;;
  release)
    [[ $# -ge 1 ]] || die "release 需要指定 patch 或 X.Y.Z"
    RELEASE_TARGET="$1"
    shift
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        -m)
          [[ $# -ge 2 ]] || die "-m 需要提供提交说明"
          COMMIT_MSG="$2"
          shift 2
          ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1" ;;
      esac
    done
    ;;
  *)
    usage
    die "未知子命令: $SUBCMD"
    ;;
esac

cd "$PROJECT_DIR"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "当前目录不是 Git 仓库"
[[ -f "$VERSION_FILE" ]] || die "缺少版本文件: $VERSION_FILE"
source "$VERSION_FILE"

validate_semver() {
  local v="$1"
  [[ "$v" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

# 返回 1 表示 a > b，0 表示相等，-1 表示 a < b
compare_semver() {
  python3 - "$1" "$2" <<'PY'
import sys
a = tuple(int(x) for x in sys.argv[1].lstrip('v').split('.'))
b = tuple(int(x) for x in sys.argv[2].lstrip('v').split('.'))
print(1 if a > b else (-1 if a < b else 0))
PY
}

check_sensitive_files() {
  local staged_list="$1"
  if echo "$staged_list" | grep -qE '(^|/)(HANDOFF\.md|CROSS_ACCOUNT_HANDOFF\.md|PROGRESS\.md|BLOCKED\.md|Psst-GitHub建库与自动发版任务书\.md|GitHub开源项目与AI-Skill主页搭建指南\.md)$|\.(p12|pem|key|cer|zip|dmg|app)$'; then
    die "检测到禁止入库或敏感/构建文件，已阻止操作:\n$staged_list"
  fi
}

check_staged_secrets() {
  local diff_out
  diff_out="$(git diff --cached -U0 || true)"
  if echo "$diff_out" | grep -qE 'BEGIN (RSA |EC |OPENSSH |PGP )?PRIVATE KEY|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|SPARKLE_EDDSA_PRIVATE_KEY=[A-Za-z0-9+/=]{30,}'; then
    die "暂存内容命中疑似私钥或访问令牌，已阻断提交与推送"
  fi
}

latest_remote_release_tag() {
  git tag -l 'v*' | grep -E '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' | python3 -c '
import sys
tags = [t.strip() for t in sys.stdin if t.strip()]
if not tags:
    sys.exit(0)
tags.sort(key=lambda t: tuple(int(x) for x in t[1:].split(".")))
print(tags[-1])
'
}

CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
HAS_ORIGIN=0
if git remote get-url origin >/dev/null 2>&1; then
  HAS_ORIGIN=1
  info "同步远端引用与标签状态 (origin)"
  if [[ "$DRY_RUN" -eq 0 ]]; then
    git fetch origin --tags --prune
  else
    git fetch origin --tags --prune 2>/dev/null || true
  fi
fi

do_sync() {
  info "运行单元测试套件"
  "$PROJECT_DIR/scripts/run_tests.sh"

  local dirty
  dirty="$(git status --porcelain)"
  if [[ -z "$dirty" ]]; then
    info "工作区干净，无需新建提交"
  else
    # 检查是否已有外部暂存；若无则仅暂存受跟踪修改及白名单路径
    local already_staged
    already_staged="$(git diff --cached --name-only)"
    if [[ -n "$already_staged" ]]; then
      info "检测到已暂存改动，将仅提交当前暂存内容"
      check_sensitive_files "$already_staged"
    else
      local preview_files
      preview_files="$(git status --porcelain | awk '{print $2}')"
      check_sensitive_files "$preview_files"
      if [[ "$DRY_RUN" -eq 1 ]]; then
        info "[DRY-RUN] 将暂存并提交以下文件:"
        echo "$preview_files"
      else
        git add -A
      fi
    fi

    if [[ "$DRY_RUN" -eq 0 ]]; then
      local staged_files
      staged_files="$(git diff --cached --name-only)"
      check_sensitive_files "$staged_files"
      check_staged_secrets
      local msg="${COMMIT_MSG:-chore: sync Psst! updates}"
      git commit -m "$msg"
    fi
  fi

  if [[ "$HAS_ORIGIN" -eq 1 ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[DRY-RUN] 将推送分支 $CURRENT_BRANCH 至 origin/$CURRENT_BRANCH（不强推、不打标签）"
    else
      if git rev-parse --verify "origin/$CURRENT_BRANCH" >/dev/null 2>&1; then
        local behind
        behind="$(git rev-list --count "HEAD..origin/$CURRENT_BRANCH")"
        if [[ "$behind" -gt 0 ]]; then
          die "远端 origin/$CURRENT_BRANCH 领先本地 $behind 个提交，请先拉取合并后再同步（禁止强推）"
        fi
      fi
      git push -u origin "$CURRENT_BRANCH"
    fi
  else
    info "未配置 origin 远端，跳过推送"
  fi
}

if [[ "$SUBCMD" == "sync" ]]; then
  do_sync
  info "同步完成"
  exit 0
fi

# === release 子命令 ===
[[ "$CURRENT_BRANCH" == "$DEFAULT_BRANCH" ]] || die "发布必须在默认分支 $DEFAULT_BRANCH 执行（当前为 $CURRENT_BRANCH）"

LATEST_TAG="$(latest_remote_release_tag || true)"
TARGET_VERSION=""
TARGET_BUILD="$PSST_BUILD_NUMBER"
NEED_BUMP=0

if [[ "$RELEASE_TARGET" == "patch" ]]; then
  if [[ -z "$LATEST_TAG" ]]; then
    # 尚无任何正式标签：沿用当前有效版本首发
    validate_semver "$PSST_VERSION" || die "version.env 中 PSST_VERSION 非法: $PSST_VERSION"
    TARGET_VERSION="$PSST_VERSION"
    TARGET_BUILD="$PSST_BUILD_NUMBER"
  else
    BASE_VER="${LATEST_TAG#v}"
    IFS='.' read -r MAJ MIN PAT <<< "$BASE_VER"
    TARGET_VERSION="${MAJ}.${MIN}.$((PAT + 1))"
    TARGET_BUILD="$((PSST_BUILD_NUMBER + 1))"
    NEED_BUMP=1
  fi
else
  validate_semver "$RELEASE_TARGET" || die "版本号必须严格符合 MAJOR.MINOR.PATCH 格式（不含前导零或后缀），收到: $RELEASE_TARGET"
  TARGET_VERSION="$RELEASE_TARGET"
  if [[ -n "$LATEST_TAG" ]]; then
    CMP="$(compare_semver "$TARGET_VERSION" "${LATEST_TAG#v}")"
    if [[ "$CMP" -le 0 ]]; then
      die "拒绝发布同版或降版：目标 v${TARGET_VERSION} 不高于最新正式版 ${LATEST_TAG}"
    fi
    TARGET_BUILD="$((PSST_BUILD_NUMBER + 1))"
    NEED_BUMP=1
  else
    # 首次发布：若指定版本与 version.env 不同则校验不降版并更新
    CMP="$(compare_semver "$TARGET_VERSION" "$PSST_VERSION")"
    if [[ "$CMP" -lt 0 ]]; then
      die "拒绝降版：目标 v${TARGET_VERSION} 低于当前工程版本 v${PSST_VERSION}"
    elif [[ "$CMP" -gt 0 ]]; then
      TARGET_BUILD="$((PSST_BUILD_NUMBER + 1))"
      NEED_BUMP=1
    fi
  fi
fi

TARGET_TAG="v${TARGET_VERSION}"
if git rev-parse -q --verify "refs/tags/${TARGET_TAG}" >/dev/null 2>&1; then
  die "标签 ${TARGET_TAG} 已存在，拒绝覆盖或移动已有标签"
fi
if [[ "$HAS_ORIGIN" -eq 1 ]] && git ls-remote --tags origin "refs/tags/${TARGET_TAG}" | grep -q .; then
  die "远端已存在标签 ${TARGET_TAG}，拒绝重复发布"
fi

info "发版计划: 最新已发=${LATEST_TAG:-无(首发)} -> 目标=${TARGET_TAG} (Build ${TARGET_BUILD}, need_bump=${NEED_BUMP})"

if [[ "$DRY_RUN" -eq 1 ]]; then
  info "[DRY-RUN] 1. 若有授权开发改动先同步至 ${DEFAULT_BRANCH}"
  if [[ "$NEED_BUMP" -eq 1 ]]; then
    info "[DRY-RUN] 2. 更新 version.env: PSST_VERSION=${TARGET_VERSION}, PSST_BUILD_NUMBER=${TARGET_BUILD}"
    info "[DRY-RUN] 3. 运行 ./scripts/run_tests.sh 并提交 chore(release): bump version to ${TARGET_TAG} (Build ${TARGET_BUILD})"
  else
    info "[DRY-RUN] 2. 沿用 version.env (v${TARGET_VERSION} Build ${TARGET_BUILD}) 并运行 ./scripts/run_tests.sh"
  fi
  info "[DRY-RUN] 4. 推送 ${DEFAULT_BRANCH} 并确认 origin/${DEFAULT_BRANCH} 包含目标提交 SHA"
  info "[DRY-RUN] 5. 创建附注标签 ${TARGET_TAG} 并执行 git push origin ${TARGET_TAG} 触发 GitHub Actions 自动发版"
  exit 0
fi

# 1. 先同步当前工作区开发改动
if [[ -n "$(git status --porcelain)" ]]; then
  do_sync
else
  info "运行发版前单元测试套件"
  "$PROJECT_DIR/scripts/run_tests.sh"
fi

# 2. 必要时更新 version.env 并提交
if [[ "$NEED_BUMP" -eq 1 ]]; then
  python3 - "$VERSION_FILE" "$TARGET_VERSION" "$TARGET_BUILD" <<'PY'
import re, sys
from pathlib import Path

p = Path(sys.argv[1])
ver, build = sys.argv[2], sys.argv[3]
text = p.read_text(encoding="utf-8")
text = re.sub(r'^PSST_VERSION=".*"$', f'PSST_VERSION="{ver}"', text, flags=re.M)
text = re.sub(r'^PSST_BUILD_NUMBER=".*"$', f'PSST_BUILD_NUMBER="{build}"', text, flags=re.M)
p.write_text(text, encoding="utf-8")
PY
  "$PROJECT_DIR/scripts/run_tests.sh"
  git add "$VERSION_FILE"
  git commit -m "chore(release): bump version to ${TARGET_TAG} (Build ${TARGET_BUILD})"
fi

# 3. 推送默认分支并确认远端包含该 SHA
RELEASE_SHA="$(git rev-parse HEAD)"
if [[ "$HAS_ORIGIN" -eq 1 ]]; then
  git push origin "$DEFAULT_BRANCH"
  git fetch origin "$DEFAULT_BRANCH"
  REMOTE_SHA="$(git rev-parse "origin/${DEFAULT_BRANCH}")"
  if ! git merge-base --is-ancestor "$RELEASE_SHA" "$REMOTE_SHA"; then
    die "远端 origin/${DEFAULT_BRANCH} (${REMOTE_SHA}) 未包含发布提交 ${RELEASE_SHA}，已中止打标签"
  fi
fi

# 4. 打附注标签并推送，触发 .github/workflows/release.yml
git tag -a "$TARGET_TAG" "$RELEASE_SHA" -m "Release ${TARGET_TAG} (Build ${TARGET_BUILD})"
if [[ "$HAS_ORIGIN" -eq 1 ]]; then
  git push origin "$TARGET_TAG"
  info "已推送标签 ${TARGET_TAG} (${RELEASE_SHA})，GitHub Actions 自动发版已触发"
  info "可使用以下命令追踪对应运行:"
  echo "  gh run list -R ${TARGET_REPO} --workflow release.yml --commit ${RELEASE_SHA} --event push"
else
  info "本地已创建标签 ${TARGET_TAG} (${RELEASE_SHA})（无 origin 远端，未推送）"
fi
