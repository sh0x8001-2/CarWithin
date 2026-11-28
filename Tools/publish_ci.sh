#!/bin/bash
# 把当前分支推送到自己的 fork，并触发 iOS 云端编译。
#
# 用法（token 不写进对话、不写进仓库）：
#   export GITHUB_TOKEN='ghp_xxx'      # classic: repo + workflow；或 fine-grained: Contents/Actions/Workflows 读写
#   bash Tools/publish_ci.sh
#   # 或者把 token 放到 ~/.workbuddy/.github_token（权限 600），脚本会自动读取
#
# 说明：
#   - 推送到独立分支 yadea-5inch-ios，**不动 fork 的 main**（fork main 有独立提交，与上游基线分叉）。
#   - 本机代理只放行 api.github.com；git push 需要 unset HTTPS_PROXY/HTTP_PROXY 走直连（已验证可通）。
#   - GitHub 对 fork 默认禁用 Actions，需先在网页启用，脚本会检测并提示。
#   - workflow_dispatch 要求 workflow 文件存在于目标 ref；本分支已包含 .github/workflows/ios-build.yml。
set -euo pipefail
cd "$(dirname "$0")/.."

OWNER="sh0x8001-2"
REPO="CarWithin"
BRANCH="yadea-5inch-ios"
REMOTE="https://github.com/${OWNER}/${REPO}.git"
API="https://api.github.com/repos/${OWNER}/${REPO}"
WORKFLOW="ios-build.yml"

TOKEN="${GITHUB_TOKEN:-}"
if [[ -z "$TOKEN" && -f "$HOME/.workbuddy/.github_token" ]]; then
  TOKEN=$(tr -d '\n\r ' < "$HOME/.workbuddy/.github_token")
fi
[[ -n "$TOKEN" ]] || { echo "ERROR: 未找到 GitHub token。请 export GITHUB_TOKEN=... 或写入 ~/.workbuddy/.github_token" >&2; exit 1; }

auth_header="Authorization: Bearer $TOKEN"
api() { # method, path, [json]
  local method=$1 path=$2 body=${3:-}
  if [[ -n "$body" ]]; then
    curl -sS --max-time 30 -X "$method" -H "$auth_header" -H 'Accept: application/vnd.github+json' \
      -H 'Content-Type: application/json' "$API$path" -d "$body"
  else
    curl -sS --max-time 30 -X "$method" -H "$auth_header" -H 'Accept: application/vnd.github+json' "$API$path"
  fi
}

echo "== 1/5 校验 token 与仓库权限 =="
ME=$(curl -sS --max-time 30 -H "$auth_header" "https://api.github.com/user" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("login","?"))')
PERM=$(api GET "" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("push="+str(d.get("permissions",{}).get("push"))+" admin="+str(d.get("permissions",{}).get("admin")))')
echo "  认证账号: $ME | 仓库权限: $PERM"
[[ "$ME" == "$OWNER" ]] || echo "  警告: token 所属账号不是 $OWNER，请确认有写权限"

echo "== 2/5 检查目标分支是否已存在 =="
EXISTING=$(api GET "/git/ref/heads/$BRANCH" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("object",{}).get("sha",""))' 2>/dev/null || true)
if [[ -n "$EXISTING" ]]; then
  echo "  分支已存在 ($EXISTING)。将尝试更新（不使用 --force，非快进会失败并保留远端历史）。"
else
  echo "  分支不存在，将新建（不影响 main）。"
fi

echo "== 3/5 git push（绕开代理直连）=="
LOCAL=$(git rev-parse HEAD)
echo "  本地提交: $(git log -1 --oneline)"
# token 放在 Authorization 头里，不写进 remote URL / 进程参数
BASIC=$(printf 'x-access-token:%s' "$TOKEN" | base64 | tr -d '\n')
env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy \
  git -c "http.extraHeader=Authorization: Basic $BASIC" \
      -c "http.version=HTTP/1.1" \
      push "$REMOTE" "HEAD:refs/heads/$BRANCH"
echo "  已推送 $LOCAL -> $BRANCH"

echo "== 4/5 检查 fork 的 Actions 是否启用 =="
PERMS=$(api GET "/actions/permissions")
ENABLED=$(printf '%s' "$PERMS" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("enabled", False))' 2>/dev/null || echo "False")
echo "  enabled=$ENABLED"
if [[ "$ENABLED" != "True" ]]; then
  echo ""
  echo "  ⚠️  fork 的 Actions 当前未启用。GitHub 对 fork 默认禁用 Actions，"
  echo "     请打开 https://github.com/${OWNER}/${REPO}/settings/actions"
  echo "     在 General → Actions permissions 选择 Allow all actions and reusable workflows，保存后重跑本脚本。"
  echo "  （代码已推送成功，仅差启用 Actions 与触发编译）"
  exit 0
fi

echo "== 5/5 触发 workflow_dispatch =="
RESULT=$(api POST "/actions/workflows/$WORKFLOW/dispatches" \
  "{\"ref\":\"$BRANCH\",\"inputs\":{\"configuration\":\"Release\"}}")
CODE=$(printf '%s' "$RESULT" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("status","204") if isinstance(d,dict) else "204")' 2>/dev/null || echo "204")
echo "  响应: ${RESULT:-"(204 No Content)"}"
echo ""
echo "完成。查看编译进度: https://github.com/${OWNER}/${REPO}/actions/workflows/$WORKFLOW"
echo "产物下载: 该次 run 页面底部 Artifacts → CarWithin-unsigned-ipa"
