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
#   - 若 fork 的 Actions 被禁用，需在网页 settings/actions 启用；dispatch 返回 403 时脚本会提示。
#   - workflow_dispatch 需要 Actions:write；workflow 通常需在默认分支注册过一次，404 时脚本会给出建议。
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

echo "== 1/6 校验 token 与仓库权限 =="
ME=$(curl -sS --max-time 30 -H "$auth_header" "https://api.github.com/user" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("login","?"))')
PERM=$(api GET "" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("push="+str(d.get("permissions",{}).get("push"))+" admin="+str(d.get("permissions",{}).get("admin")))')
echo "  认证账号: $ME | 仓库权限: $PERM"
[[ "$ME" == "$OWNER" ]] || echo "  警告: token 所属账号不是 $OWNER，请确认有写权限"

echo "== 2/6 检查目标分支是否已存在 =="
EXISTING=$(api GET "/git/ref/heads/$BRANCH" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("object",{}).get("sha",""))' 2>/dev/null || true)
if [[ -n "$EXISTING" ]]; then
  echo "  分支已存在 ($EXISTING)。将尝试更新（不使用 --force，非快进会失败并保留远端历史）。"
else
  echo "  分支不存在，将新建（不影响 main）。"
fi

echo "== 3/6 git push（绕开代理直连）=="
LOCAL=$(git rev-parse HEAD)
echo "  本地提交: $(git log -1 --oneline)"
# token 放在 Authorization 头里，不写进 remote URL / 进程参数
BASIC=$(printf '%s:%s' "$OWNER" "$TOKEN" | base64 | tr -d '\n')
if PUSH_OUT=$(env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy \
                -u ALL_PROXY -u all_proxy \
  git -c "http.extraHeader=Authorization: Basic $BASIC" \
      -c "http.version=HTTP/1.1" \
      push "$REMOTE" "HEAD:refs/heads/$BRANCH" 2>&1); then
  echo "  已推送 $LOCAL -> $BRANCH"
else
  printf '%s\n' "$PUSH_OUT" | tail -20
  echo ""
  echo "  推送失败排查："
  echo "   - 403 Permission ... denied → PAT 的 Contents 权限必须是 Read and Write，且仓库范围包含本 fork"
  echo "   - refusing to allow ... workflow ... → PAT 的 Workflows 权限必须是 Read and Write"
  echo "   - non-fast-forward → 远端分支有独立提交，脚本不使用 --force，需人工处理"
  exit 1
fi

echo "== 4/6 确认 workflow 文件已随分支推送 =="
# 细粒度 PAT 通常无权读取 /actions/permissions（仓库管理端点，会返回 403），
# 因此不依赖它判断，改为确认分支上的 workflow 文件，再以 dispatch 的 HTTP 状态码为准。
CONTENT_RESP=$(curl -sS --max-time 30 -w '\n%{http_code}' \
  -H "$auth_header" -H 'Accept: application/vnd.github+json' \
  "$API/contents/.github/workflows/$WORKFLOW?ref=$BRANCH")
CONTENT_CODE="${CONTENT_RESP##*$'\n'}"
if [[ "$CONTENT_CODE" != "200" ]]; then
  echo "  ⚠️ 在 $BRANCH 上未找到 .github/workflows/$WORKFLOW (HTTP $CONTENT_CODE)"
  echo "     响应: ${CONTENT_RESP%$'\n'*}"
  exit 1
fi
echo "  已确认 .github/workflows/$WORKFLOW 存在于 $BRANCH"

echo "== 5/6 触发 workflow_dispatch =="
DISPATCH_RESP=$(curl -sS --max-time 30 -w '\n%{http_code}' -X POST \
  -H "$auth_header" -H 'Accept: application/vnd.github+json' \
  -H 'Content-Type: application/json' \
  "$API/actions/workflows/$WORKFLOW/dispatches" \
  -d "{\"ref\":\"$BRANCH\",\"inputs\":{\"configuration\":\"Release\"}}")
DISPATCH_CODE="${DISPATCH_RESP##*$'\n'}"
DISPATCH_BODY="${DISPATCH_RESP%$'\n'*}"
case "$DISPATCH_CODE" in
  200|204)
    echo "  已触发 (HTTP $DISPATCH_CODE)"
    if [[ -n "$DISPATCH_BODY" ]]; then
      printf '%s' "$DISPATCH_BODY" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("  run:", d.get("html_url") or d.get("run_url") or d.get("workflow_run_id",""))' 2>/dev/null || true
    fi
    ;;
  403)
    echo "  ⚠️ HTTP 403，无法触发：${DISPATCH_BODY}"
    echo ""
    echo "  常见原因（按概率）："
    echo "   1) fork 的 Actions 被禁用 → 打开 https://github.com/${OWNER}/${REPO}/settings/actions"
    echo "      General → Actions permissions → Allow all actions and reusable workflows，保存后重跑本脚本"
    echo "   2) fine-grained PAT 缺少 Actions 写权限 → PAT 设置页把 Actions 设为 Read and Write"
    echo "  （代码已推送成功，仅差这一步）"
    exit 0
    ;;
  404)
    echo "  ⚠️ HTTP 404：${DISPATCH_BODY}"
    echo "     workflow_dispatch 要求该 workflow 已被 GitHub 注册（通常需在默认分支存在过一次）。"
    echo "     可选处理：把 fork 的默认分支临时切到 $BRANCH，或在 main 上也放一份 ios-build.yml。"
    echo "     另外请确认 https://github.com/${OWNER}/${REPO}/settings/actions 已允许 Actions。"
    exit 1
    ;;
  *)
    echo "  ⚠️ HTTP $DISPATCH_CODE: ${DISPATCH_BODY}"
    exit 1
    ;;
esac

echo ""
echo "== 6/6 确认 run 已创建 =="
sleep 3
RUNS_RESP=$(curl -sS --max-time 30 -w '\n%{http_code}' \
  -H "$auth_header" -H 'Accept: application/vnd.github+json' \
  "$API/actions/workflows/$WORKFLOW/runs?per_page=1")
RUNS_CODE="${RUNS_RESP##*$'\n'}"
RUNS_BODY="${RUNS_RESP%$'\n'*}"
if [[ "$RUNS_CODE" == "200" ]]; then
  printf '%s' "$RUNS_BODY" | python3 -c '
import json,sys
d=json.load(sys.stdin)
runs=d.get("workflow_runs",[])
if not runs:
    print("  暂无 run 记录：请确认 fork 的 Actions 已启用（settings/actions）")
else:
    r=runs[0]
    print("  最新 run: #%s | %s | %s" % (r.get("run_number","?"), r.get("status"), r.get("conclusion") or "running"))
    print("  链接: %s" % r.get("html_url",""))
' 2>/dev/null || echo "  run 列表解析失败（不影响触发）"
else
  echo "  查询 runs 返回 HTTP $RUNS_CODE（不影响已触发的编译）"
fi
echo ""
echo "完成。查看编译进度: https://github.com/${OWNER}/${REPO}/actions/workflows/$WORKFLOW"
echo "产物下载: 该次 run 页面底部 Artifacts → CarWithin-unsigned-ipa"
