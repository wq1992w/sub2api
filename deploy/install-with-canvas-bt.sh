#!/usr/bin/env bash

set -Eeuo pipefail

SUB2API_REPO="Wei-Shaw/sub2api"
SUB2API_INSTALLER_URL="https://raw.githubusercontent.com/${SUB2API_REPO}/main/deploy/install.sh"
CANVAS_REPO="basketikun/infinite-canvas"
CANVAS_REF="63f6c597911a18954ea7ae26aa0b56dea27fbfce"
SUB2API_DIR="/opt/sub2api"
SUB2API_INTERNAL_PORT="18080"
WEB_ROOT="/opt/sub2api-canvas-web"
NGINX_BIN="/www/server/nginx/sbin/nginx"
NGINX_CONF="/www/server/panel/vhost/nginx/sub2api-canvas.conf"
SYSTEMD_DROPIN="/etc/systemd/system/sub2api.service.d/90-sub2api-canvas.conf"
STATE="/etc/sub2api-canvas-installer"
PUBLIC_PORT=""
SERVER_IP=""
ASSUME_YES="false"
TEMP_DIR=""
REUSE_SUB2API="false"
SYSTEMD_DROPIN_PREEXISTING="false"

log() { printf '\033[1;34m[信息]\033[0m %s\n' "$*"; }
ok() { printf '\033[1;32m[完成]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[注意]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }

cleanup() {
    if [[ -n "${TEMP_DIR}" && -d "${TEMP_DIR}" ]]; then
        rm -rf -- "${TEMP_DIR}"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
宝塔 Ubuntu 24.04 一键安装 Sub2API + Infinite Canvas

用法：
  sudo bash deploy/install-with-canvas-bt.sh [选项]

选项：
  --ip <IPv4>                 指定服务器公网 IP；默认自动检测
  --port <端口>              设置对外访问端口；不填时安装过程中选择
  --public-port <端口>        --port 的兼容写法
  -y, --yes                   跳过确认
  -h, --help                  显示帮助

安装后：
  http://服务器IP:端口/          Sub2API
  http://服务器IP:端口/canvas/  Infinite Canvas
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ip) SERVER_IP="${2:-}"; shift 2 ;;
        --port|--public-port) PUBLIC_PORT="${2:-}"; shift 2 ;;
        -y|--yes) ASSUME_YES="true"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

[[ "$(id -u)" -eq 0 ]] || die "请使用 root 权限运行。"
[[ -r /etc/os-release ]] || die "无法识别操作系统。"
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == "ubuntu" && "${VERSION_ID:-}" == "24.04" ]] || die "此安装器仅支持 Ubuntu 24.04，当前为 ${PRETTY_NAME:-未知系统}。"
if [[ -z "$PUBLIC_PORT" ]]; then
    if [[ -r /dev/tty ]]; then
        read -r -p "请输入 Sub2API 对外访问端口 [8088]: " PUBLIC_PORT </dev/tty || true
    fi
    PUBLIC_PORT="${PUBLIC_PORT:-8088}"
fi
[[ "${PUBLIC_PORT}" =~ ^[1-9][0-9]{0,4}$ ]] && (( PUBLIC_PORT >= 1 && PUBLIC_PORT <= 65535 )) || die "对外端口无效。"

case "$PUBLIC_PORT" in "$SUB2API_INTERNAL_PORT") die "入口端口与内部服务冲突。" ;; esac
case "$(uname -m)" in
    x86_64) RELEASE_ARCH="amd64" ;;
    aarch64|arm64) RELEASE_ARCH="arm64" ;;
    *) die "不支持的 CPU 架构：$(uname -m)" ;;
esac

if ! command -v curl >/dev/null 2>&1; then
    apt-get update
    apt-get install -y ca-certificates curl
fi

if [[ -z "${SERVER_IP}" ]]; then
    SERVER_IP="$(curl -4fsS --connect-timeout 5 --max-time 10 https://api.ipify.org 2>/dev/null || true)"
fi
if [[ -z "${SERVER_IP}" ]]; then
    SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
fi
[[ "${SERVER_IP}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "无法检测服务器 IPv4，请使用 --ip 手动指定。"

IFS=. read -r -a octets <<< "$SERVER_IP"
for octet in "${octets[@]}"; do (( 10#$octet <= 255 )) || die "IPv4 无效"; done

PUBLIC_ORIGIN="http://${SERVER_IP}"
if [[ "${PUBLIC_PORT}" != "80" ]]; then
    PUBLIC_ORIGIN="${PUBLIC_ORIGIN}:${PUBLIC_PORT}"
fi

cat <<EOF

即将安装：
  Sub2API：         ${PUBLIC_ORIGIN}/
  Infinite Canvas：${PUBLIC_ORIGIN}/canvas/
  Sub2API 本机后端：127.0.0.1:${SUB2API_INTERNAL_PORT}
  数据库和 Redis：  按原版安装向导填写现有服务地址

EOF

if [[ "${ASSUME_YES}" != "true" ]]; then
    read -r -p "继续安装？[y/N] " answer
    [[ "${answer}" =~ ^[Yy]$ ]] || exit 0
fi


[[ -x "$NGINX_BIN" && -d "$(dirname "$NGINX_CONF")" ]] || die "需要宝塔 Nginx。"
command -v ss >/dev/null || die "需要 iproute2 的 ss。"
exec 9>/run/lock/sub2api-canvas.lock
flock -n 9 || die "另一安装进程正在运行。"
"$NGINX_BIN" -t
TEMP_DIR="$(mktemp -d)"
managed=false
if [[ -f "$STATE/environment" ]]; then
    [[ "$(stat -c '%u:%a' "$STATE")" == 0:700 && "$(stat -c '%u:%a' "$STATE/environment")" == 0:600 ]] || die "安装状态文件权限异常。"
    source "$STATE/environment"
    [[ "$PUBLIC_PORT" == "$INSTALL_PORT" ]] || die "本次请使用 --public-port $INSTALL_PORT 。"
    managed=true
    if [[ -x "$SUB2API_DIR/sub2api" && -f /etc/systemd/system/sub2api.service ]]; then
        REUSE_SUB2API="true"
    elif [[ -e "$SUB2API_DIR" || -e /etc/systemd/system/sub2api.service ]]; then
        die "检测到未完成的 Sub2API 安装，请先检查 /opt/sub2api 和 sub2api.service。"
    fi
else
    for path in "$STATE" "$WEB_ROOT" "$NGINX_CONF" "$SYSTEMD_DROPIN"; do
        [[ ! -e "$path" && ! -L "$path" ]] || die "已有 $path，停止全新安装。"
    done
    if [[ -x "$SUB2API_DIR/sub2api" && -f /etc/systemd/system/sub2api.service ]]; then
        REUSE_SUB2API="true"
    elif [[ -e "$SUB2API_DIR" || "$(systemctl show sub2api.service -p LoadState --value)" != not-found ]]; then
        die "检测到不完整或非官方的 Sub2API 安装，停止以免覆盖现有数据。"
    elif id sub2api >/dev/null 2>&1; then
        die "已有 sub2api 系统用户，但未找到官方安装文件。"
    fi
fi

for port in "$PUBLIC_PORT" "$SUB2API_INTERNAL_PORT"; do
    listener="$(ss -Hlnpt "sport = :$port")"
    [[ -n "$listener" ]] || continue
    if "$managed" || "$REUSE_SUB2API"; then
        case "$port" in
            "$PUBLIC_PORT")
                if [[ -f "$NGINX_CONF" && "$listener" == *'"nginx"'* ]] ||
                    [[ "$REUSE_SUB2API" == "true" && "$listener" == *'"sub2api"'* ]]; then
                    continue
                fi
                ;;
            "$SUB2API_INTERNAL_PORT") systemctl is-active --quiet sub2api && "$listener" == *'"sub2api"'* && continue ;;
        esac
    fi
    die "TCP $port 已被占用。入口冲突可改用 --public-port。"
done

public_probe() {
    local origin="http://127.0.0.1:$PUBLIC_PORT"
    curl -fsS --max-time 10 "$origin/health" >/dev/null &&
    curl -fsS --max-time 10 "$origin/canvas/" -o "$TEMP_DIR/probe.html" &&
    cmp -s "$TEMP_DIR/probe.html" "$WEB_ROOT/canvas/index.html" &&
    curl -fsS --max-time 10 "$origin/canvas/config.js" -o "$TEMP_DIR/probe.js" &&
    cmp -s "$TEMP_DIR/probe.js" "$WEB_ROOT/canvas/config.js"
}
if [[ -f "$STATE/complete" ]]; then
    public_probe || die "已安装，但入口检查失败。请检查宝塔 Nginx 和 systemctl status sub2api。"
    ok "$PUBLIC_ORIGIN/ 和 $PUBLIC_ORIGIN/canvas/ 可访问。"
    exit 0
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl git xz-utils iproute2 util-linux
command -v script >/dev/null || die "需要 util-linux 提供的 script 命令。"

log "下载并构建去广告版 Infinite Canvas……"
CANVAS_SOURCE="${TEMP_DIR}/infinite-canvas"
git init -q "${CANVAS_SOURCE}"
git -C "${CANVAS_SOURCE}" remote add origin "https://github.com/${CANVAS_REPO}.git"
git -C "${CANVAS_SOURCE}" fetch --depth 1 origin "${CANVAS_REF}"
git -C "${CANVAS_SOURCE}" checkout -q FETCH_HEAD

cat > "${TEMP_DIR}/infinite-canvas.patch" <<'PATCH'
diff --git a/apps/web/index.html b/apps/web/index.html
index a8372ea..a664508 100644
--- a/apps/web/index.html
+++ b/apps/web/index.html
@@ -4,7 +4,7 @@
         <meta charset="UTF-8" />
         <meta name="viewport" content="width=device-width, initial-scale=1.0" />
         <meta name="description" content="一个无限画布创作工具" />
-        <link rel="icon" href="/logo.svg" />
+        <link rel="icon" href="%BASE_URL%logo.svg" />
         <title>无限画布</title>
         <script>
             try {
@@ -17,7 +17,7 @@
     </head>
     <body class="bg-background text-foreground antialiased">
         <div id="root"></div>
-        <script src="/config.js"></script>
-        <script type="module" src="/src/main.tsx"></script>
+        <script src="%BASE_URL%config.js"></script>
+        <script type="module" src="/src/main.tsx"></script>
     </body>
 </html>
diff --git a/apps/web/src/router.tsx b/apps/web/src/router.tsx
index 6720928..e764f7e 100644
--- a/apps/web/src/router.tsx
+++ b/apps/web/src/router.tsx
@@ -32,4 +32,4 @@ export const router = createBrowserRouter([
             { path: "*", element: <NotFound /> },
         ],
     },
-]);
+], { basename: import.meta.env.BASE_URL });
diff --git a/packages/workbench/src/components/layout/channel-editor-panel.tsx b/packages/workbench/src/components/layout/channel-editor-panel.tsx
index 2afdc24..642e6c4 100644
--- a/packages/workbench/src/components/layout/channel-editor-panel.tsx
+++ b/packages/workbench/src/components/layout/channel-editor-panel.tsx
@@ -7,7 +7,7 @@ import { Button as SettingsButton } from "@infinite-canvas/plugin-sdk/ui/button"
 import { Input as SettingsInput } from "@infinite-canvas/plugin-sdk/ui/input";
 import { ChevronRight, CircleAlert, CircleX, CodeXml, LoaderCircle, Plus, RefreshCw, Search, Trash2 } from "lucide-react";
 import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@infinite-canvas/plugin-sdk/ui/select";
-import { useEffect, useId, useRef, useState, type ReactNode } from "react";
+import { useEffect, useId, useRef, useState } from "react";
 import { toast } from "sonner";
 
 import { ModelIcon } from "@workbench/components/model-icon";
@@ -24,7 +24,7 @@ import { ChannelSegments } from "./channel-segments";
 import { SettingsPasswordInput } from "./settings-network-controls";
 import styles from "./app-config-modal.module.css";
 
-export function ChannelEditorPanel({ channel, groupId, onChange, newChannel, sponsors }: { channel: ModelChannel; groupId?: string; onChange: (channel: ModelChannel) => void; newChannel?: boolean; sponsors?: ReactNode }) {
+export function ChannelEditorPanel({ channel, groupId, onChange, newChannel }: { channel: ModelChannel; groupId?: string; onChange: (channel: ModelChannel) => void; newChannel?: boolean }) {
     usePluginStore((state) => state.revision);
     const savedScripts = useCallScriptStore((state) => state.scripts);
     const removedBuiltinIds = useCallScriptStore((state) => state.removedBuiltinIds);
@@ -150,7 +150,6 @@ export function ChannelEditorPanel({ channel, groupId, onChange, newChannel, spo
                             {formatControl}
                             {fetchControl}
                         </div>
-                        {sponsors}
                     </div>
                 ) : group ? (
                     <div className="channel-models settings-network generation-workspace-controls flex min-h-0 flex-1 flex-col gap-4 max-lg:flex-none">
diff --git a/packages/workbench/src/components/layout/config-channels.tsx b/packages/workbench/src/components/layout/config-channels.tsx
index b6a39c2..59b6a67 100644
--- a/packages/workbench/src/components/layout/config-channels.tsx
+++ b/packages/workbench/src/components/layout/config-channels.tsx
@@ -1,10 +1,9 @@
 import { Button } from "@infinite-canvas/plugin-sdk/ui/button";
 import { Input } from "@infinite-canvas/plugin-sdk/ui/input";
-import { ExternalLink, Plus, Trash2 } from "lucide-react";
+import { Plus, Trash2 } from "lucide-react";
 import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@infinite-canvas/plugin-sdk/ui/select";
 import { toast } from "sonner";
 import type { ModelChannel } from "@infinite-canvas/shared/channels";
-import { channelSponsors, type ChannelSponsor } from "@workbench/constant/channel-sponsors";
 import { createModelChannel, createModelGroup, normalizeChannelModels, updateChannels, useConfigStore } from "@workbench/stores/use-config-store";
 import { workbenchMessageOptions } from "@workbench/components/ui/sonner";
 import { ChannelEditorPanel } from "./channel-editor-panel";
@@ -18,7 +17,6 @@ export function ConfigChannels({ signal }: { signal: AbortSignal }) {
     const channels = config.channels;
     const selectedChannel = channels.find((channel) => channel.id === requestedSelection.channelId) ?? channels[0];
     const groupId = selectedChannel?.groups.find((group) => group.id === requestedSelection.groupId)?.id ?? selectedChannel?.groups[0]?.id;
-    // 只有当前渠道真正有了模型才切到分组与模型列表；名称、地址、密钥的变化都留在赞助商视图。
     const newChannel = Boolean(selectedChannel && !selectedChannel.groups.some((group) => group.models.length));
     const saveChannels = (next: ModelChannel[]) => {
         if (signal.aborted) return;
@@ -35,12 +33,6 @@ export function ConfigChannels({ signal }: { signal: AbortSignal }) {
         saveChannels([...channels, channel]);
         useConfigStore.setState({ configSelection: { tab: "builtin:channels", channelId: channel.id, groupId: channel.groups[0]?.id } });
     };
-    const applySponsor = (sponsor: ChannelSponsor) => {
-        if (!selectedChannel) return;
-        const current = useConfigStore.getState().config.channels.find((channel) => channel.id === selectedChannel.id) ?? selectedChannel;
-        updateChannel({ ...current, name: sponsor.name, baseUrl: sponsor.baseUrl });
-        toast.success(`当前已切换到「${sponsor.name}」赞助商渠道`, { ...workbenchMessageOptions.success, id: "channel-sponsor" });
-    };
     const addGroup = (channel: ModelChannel) => {
         const group = createModelGroup({ name: `分组 ${channel.groups.length + 1}` });
         updateChannel({ ...channel, groups: [...channel.groups, group] });
@@ -114,8 +106,7 @@ export function ConfigChannels({ signal }: { signal: AbortSignal }) {
                         </div>
                     </div> : null}
                     <div className="min-h-0 min-w-0 flex-1">
-                        {selectedChannel ? <ChannelEditorPanel key={`${selectedChannel.id}:${groupId ?? ""}`} channel={selectedChannel} groupId={groupId} onChange={updateChannel} newChannel={newChannel}
-                            sponsors={newChannel ? <ChannelSponsorPicker onPick={applySponsor} /> : undefined} /> : <div className="flex h-full flex-col">
+                        {selectedChannel ? <ChannelEditorPanel key={`${selectedChannel.id}:${groupId ?? ""}`} channel={selectedChannel} groupId={groupId} onChange={updateChannel} newChannel={newChannel} /> : <div className="flex h-full flex-col">
                             <h2 className="m-0 flex h-14 shrink-0 items-center border-b border-(--channel-line) px-4 text-sm font-semibold">模型</h2>
                             <div className="flex flex-1 items-center justify-center px-6 text-sm text-muted-foreground">选择渠道和分组，管理模型及调用方式。</div>
                         </div>}
@@ -126,43 +117,6 @@ export function ConfigChannels({ signal }: { signal: AbortSignal }) {
     </div>;
 }
 
-function ChannelSponsorPicker({ onPick }: { onPick: (sponsor: ChannelSponsor) => void }) {
-    return <div className="flex min-h-0 flex-1 flex-col">
-        <div className="flex min-w-0 shrink-0 items-center justify-between gap-4">
-            <h2 className="m-0 shrink-0 text-sm font-semibold">赞助商渠道</h2>
-            <p className="m-0 min-w-0 truncate text-right text-xs text-(--channel-secondary)">选择后自动填写渠道名称和服务地址；也可在上方手动填写地址，填写 API Key 后拉取模型列表。</p>
-        </div>
-        <div className="thin-scrollbar mt-4 grid min-h-0 flex-1 content-start gap-3 overflow-y-auto overscroll-contain pr-1 sm:grid-cols-2">
-            {channelSponsors.map((sponsor) => {
-                return <div key={sponsor.id} className="flex min-w-0 items-center rounded-xl border border-(--channel-line) transition-colors hover:bg-(--settings-hover)">
-                    <button type="button" onClick={() => onPick(sponsor)} className="flex min-w-0 flex-1 items-center gap-3 p-3 text-left">
-                        <span className="flex h-10 w-24 shrink-0 items-center justify-center overflow-hidden rounded-lg px-2 dark:bg-stone-200"><img src={sponsor.logo} alt="" fetchPriority="high" className="h-7 max-w-full object-contain" /></span>
-                        <span className="min-w-0 flex-1">
-                            <span className="block truncate text-sm font-semibold">{sponsor.name}</span>
-                            <span className="mt-0.5 block truncate text-xs text-(--channel-secondary)">{sponsorHost(sponsor.baseUrl)} · {sponsor.description}</span>
-                        </span>
-                    </button>
-                    <div className="mr-3 flex shrink-0 items-center gap-2">
-                        <Button type="button" variant="outline" size="xs" aria-label={`打开 ${sponsor.name} 官网`} title={`打开 ${sponsor.name} 官网`}
-                            onClick={() => window.open(sponsor.website, "_blank", "noopener,noreferrer")}>
-                            <ExternalLink aria-hidden className="size-3" />官网
-                        </Button>
-                        <Button type="button" size="xs" onClick={() => onPick(sponsor)}>使用</Button>
-                    </div>
-                </div>;
-            })}
-        </div>
-    </div>;
-}
-
-function sponsorHost(baseUrl: string) {
-    try {
-        return new URL(baseUrl).host;
-    } catch {
-        return baseUrl;
-    }
-}
-
 function RemoveNavigationItem({ title, label, question, compact, onConfirm }: { title: string; label: string; question: string; compact?: boolean; onConfirm: () => void }) {
     return <ChannelRemoveConfirmation question={question} onConfirm={onConfirm}>
         <Button type="button" variant="ghost" size={compact ? "xs" : "default"} aria-label={label} title={title}
diff --git a/packages/workbench/src/constant/channel-sponsors.ts b/packages/workbench/src/constant/channel-sponsors.ts
deleted file mode 100644
index 6b04b9c..0000000
--- a/packages/workbench/src/constant/channel-sponsors.ts
+++ /dev/null
@@ -1,21 +0,0 @@
-export type ChannelSponsor = {
-    id: string;
-    name: string;
-    description: string;
-    baseUrl: string;
-    website: string;
-    logo: string;
-};
-
-export const channelSponsors: ChannelSponsor[] = [
-    { id: "kunrouai", name: "坤肉AI", description: "AI 视觉创作与 API 开放平台", baseUrl: "https://api.kunrouai.com", website: "https://kunrouai.com/?utm_source=infinite-canvas", logo: "/sponsors/kunrouai.svg" },
-    { id: "apimart", name: "APIMart", description: "低价图片、视频生成 API", baseUrl: "https://api.apimart.ai", website: "https://go.apimart.ai/gh-infinite-canvas", logo: "/sponsors/apimart.png" },
-    { id: "atlascloud", name: "Atlas Cloud", description: "全模态 AI 推理平台", baseUrl: "https://api.atlascloud.ai", website: "https://www.atlascloud.ai/zh?utm_source=github&utm_medium=link&utm_campaign=infinite-canvas", logo: "/sponsors/atlascloud.svg" },
-    { id: "metaso", name: "秘塔科技", description: "MiniMax H3 视频生成 API", baseUrl: "https://metaso.cn/api", website: "https://metaso.cn/minimax-h3/?s=infinite", logo: "/sponsors/metaso.jpg" },
-    { id: "88api", name: "88API", description: "无限画布深度优化分支", baseUrl: "https://88api.net", website: "https://88api.net/sign-up?aff=zbs9", logo: "/sponsors/88api.png" },
-    { id: "infistar", name: "无限星河AI", description: "全能多模态 API", baseUrl: "https://www.infistar.cc", website: "https://www.infistar.cc/register?aff=4X3V9NA9&ref_source=link", logo: "/sponsors/infistar.png" },
-    { id: "compshare", name: "优云智算", description: "H3 视频生成 API", baseUrl: "https://api.modelverse.cn", website: "https://www.compshare.cn/video-studio?ytag=GPU_YY_YX_git_infinite-canvas", logo: "/sponsors/compshare.svg" },
-    { id: "packycode", name: "PackyCode", description: "稳定高效的 API 中转服务", baseUrl: "https://www.packyapi.com", website: "https://www.packyapi.com/register?aff=34VV", logo: "/sponsors/packycode.png" },
-    { id: "klong", name: "Klong", description: "AI API 中转服务", baseUrl: "https://api.klong.lat", website: "https://api.klong.lat", logo: "/sponsors/klong.png" },
-    { id: "heyroute", name: "HeyRoute", description: "全能多模态 API 服务商", baseUrl: "https://heyroute.ai", website: "https://heyroute.ai/basketikun", logo: "/sponsors/heyroute.svg" },
-];
PATCH

git -C "${CANVAS_SOURCE}" apply "${TEMP_DIR}/infinite-canvas.patch"
rm -rf -- "${CANVAS_SOURCE}/packages/workbench/public/sponsors"

# 构建工具只解压到本次临时目录。
case "$RELEASE_ARCH" in amd64) node_arch=x64 ;; arm64) node_arch=arm64 ;; esac
node_dist=https://nodejs.org/dist/latest-v24.x
curl -fsSL "$node_dist/SHASUMS256.txt" -o "$TEMP_DIR/node-checksums"
node_archive="$(awk -v arch="$node_arch" '$2 ~ ("^node-v24\\.[0-9]+\\.[0-9]+-linux-" arch "\\.tar\\.xz$") {print $2}' "$TEMP_DIR/node-checksums")"
[[ -n "$node_archive" ]] || die "没有找到当前架构的 Node.js 24。"
curl -fsSL "$node_dist/$node_archive" -o "$TEMP_DIR/$node_archive"
(cd "$TEMP_DIR" && awk -v f="$node_archive" '$2 == f' node-checksums | sha256sum -c -)
mkdir "$TEMP_DIR/node"
tar -xJf "$TEMP_DIR/$node_archive" -C "$TEMP_DIR/node" --strip-components=1
export PATH="$TEMP_DIR/node/bin:$PATH"
npm install --prefix "$TEMP_DIR/tools" --no-audit --no-fund pnpm@12.6.0
export PATH="$TEMP_DIR/tools/node_modules/.bin:$PATH"

# 公网 HTTP 的基础界面需要 UUID。插件等安全上下文功能通过 HTTPS 使用。
cat >> "$CANVAS_SOURCE/packages/workbench/public/config.js" <<'JS'
if (!globalThis.crypto.randomUUID) {
    globalThis.crypto.randomUUID = function () {
        const bytes = crypto.getRandomValues(new Uint8Array(16));
        bytes[6] = (bytes[6] & 15) | 64;
        bytes[8] = (bytes[8] & 63) | 128;
        const hex = Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");
        return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join("-");
    };
}
JS
# JSX 内联样式中的绝对路径不会被 Vite base 转换。
sed -i 's|url(/logo.svg)|url(/canvas/logo.svg)|g' \
    "$CANVAS_SOURCE/packages/workbench/src/layouts/user-layout.tsx" \
    "$CANVAS_SOURCE/packages/workbench/src/components/agent/agent-beam.tsx"
sed -i 's|/agents/|/canvas/agents/|g' "$CANVAS_SOURCE/packages/workbench/src/components/agent/agent-beam.tsx"
sed -i 's|"/icons/|"/canvas/icons/|g' "$CANVAS_SOURCE/packages/workbench/src/lib/model-utils.ts"
pnpm --dir "$CANVAS_SOURCE" --filter '@infinite-canvas/web...' install --frozen-lockfile --ignore-scripts
VITE_BASE=/canvas/ pnpm --dir "$CANVAS_SOURCE" --filter @infinite-canvas/web build
dist="$CANVAS_SOURCE/apps/web/dist"
for asset in index.html config.js logo.svg plugin-files-sw.js; do [[ -s "$dist/$asset" ]] || die "画布产物缺少 $asset"; done
grep -Fq '/canvas/assets/' "$dist/index.html" || die "画布资源路径错误。"

if ! "$managed"; then
    state_stage="$(mktemp -d /etc/sub2api-canvas-stage.XXXXXXXX)"
    (umask 077; printf 'INSTALL_PORT=%q\n' "$PUBLIC_PORT" > "$state_stage/environment")
    mv -T "$state_stage" "$STATE"
fi

if [[ "$REUSE_SUB2API" != "true" ]]; then
    log "通过 Sub2API 官方安装脚本安装主程序……"
    curl -fL "$SUB2API_INSTALLER_URL" -o "$TEMP_DIR/sub2api-install.sh"
    printf '1\n127.0.0.1\n%s\n' "$SUB2API_INTERNAL_PORT" |
        script -qefc "bash '$TEMP_DIR/sub2api-install.sh' install" /dev/null
fi
install -d -m 0755 "$(dirname "$SYSTEMD_DROPIN")"
if [[ -f "$SYSTEMD_DROPIN" ]]; then
    cp -p "$SYSTEMD_DROPIN" "$TEMP_DIR/previous-service.conf"
    SYSTEMD_DROPIN_PREEXISTING="true"
fi
cat > "$SYSTEMD_DROPIN" <<EOF
[Service]
Environment=SERVER_HOST=127.0.0.1
Environment=SERVER_PORT=${SUB2API_INTERNAL_PORT}
EOF
restore_sub2api_listener() {
    if [[ "$SYSTEMD_DROPIN_PREEXISTING" == "true" ]]; then
        cp -p "$TEMP_DIR/previous-service.conf" "$SYSTEMD_DROPIN"
    else
        rm -f -- "$SYSTEMD_DROPIN"
    fi
    systemctl daemon-reload || true
    systemctl restart sub2api || true
}
systemctl daemon-reload
systemctl enable sub2api
systemctl restart sub2api

log "等待 Sub2API 启动……"
for _ in $(seq 1 40); do
    if curl -fsS "http://127.0.0.1:${SUB2API_INTERNAL_PORT}/health" >/dev/null 2>&1; then
        break
    fi
    sleep 2
done
curl -fsS "http://127.0.0.1:${SUB2API_INTERNAL_PORT}/health" >/dev/null || {
    journalctl -u sub2api -n 80 --no-pager >&2
    restore_sub2api_listener
    die "Sub2API 启动失败。"
}

install -d -m 0755 "$WEB_ROOT"
release_dir="$(mktemp -d "$WEB_ROOT/release.XXXXXXXX")"
cp -a "$dist/." "$release_dir/"
chmod -R u=rwX,go=rX "$release_dir"
ln -sfn "$release_dir" "$WEB_ROOT/canvas.next"
mv -Tf "$WEB_ROOT/canvas.next" "$WEB_ROOT/canvas"

log "配置 IP 和本机域名反代共用的 Nginx 入口……"
cat > "$TEMP_DIR/site.conf" <<EOF
# Managed by install-with-canvas-bt.sh
map "\$remote_addr:\$http_x_forwarded_proto" \$sub2api_canvas_proto {
    default \$scheme;
    "127.0.0.1:https" https;
}
map "\$remote_addr:\$http_x_real_ip" \$sub2api_canvas_client {
    default \$remote_addr;
    ~^127[.]0[.]0[.]1:(?<canvas_forwarded_client>[0-9a-fA-F:.]+)$ \$canvas_forwarded_client;
}
map \$http_upgrade \$sub2api_canvas_connection {
    default upgrade;
    '' '';
}
server {
    listen ${PUBLIC_PORT} default_server;
    server_name _;
    absolute_redirect off;
    client_max_body_size 256m;
    root ${WEB_ROOT};

    location = /canvas { return 302 /canvas/; }
    location ^~ /canvas/ {
        access_log off;
        add_header Referrer-Policy no-referrer always;
        if (\$arg_token != "") { return 302 \$uri; }
        try_files \$uri \$uri/ /canvas/index.html;
    }
    location / {
        proxy_pass http://127.0.0.1:${SUB2API_INTERNAL_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Real-IP \$sub2api_canvas_client;
        proxy_set_header X-Forwarded-For \$sub2api_canvas_client;
        proxy_set_header X-Forwarded-Proto \$sub2api_canvas_proto;
        proxy_set_header Forwarded "";
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$sub2api_canvas_connection;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
        proxy_cache off;
    }
}
EOF

if [[ -f "$NGINX_CONF" ]]; then cp -p "$NGINX_CONF" "$TEMP_DIR/previous-site.conf"; fi
install -m 0644 "$TEMP_DIR/site.conf" "$NGINX_CONF.new"
mv -fT "$NGINX_CONF.new" "$NGINX_CONF"
if ! "$NGINX_BIN" -t || ! "$NGINX_BIN" -s reload; then
    if [[ -f "$TEMP_DIR/previous-site.conf" ]]; then
        cp -p "$TEMP_DIR/previous-site.conf" "$NGINX_CONF"
    else
        rm -f -- "$NGINX_CONF"
    fi
    restore_sub2api_listener
    die "Nginx 未能加载入口，已恢复此前的配置文件。"
fi
for _ in {1..10}; do public_probe && break; sleep 1; done
public_probe || die "入口自检失败，请检查宝塔 Nginx 是否加载 $NGINX_CONF。"

(umask 077
 cat > "$STATE/install-info" <<EOF
Sub2API：${PUBLIC_ORIGIN}/
Infinite Canvas：${PUBLIC_ORIGIN}/canvas/
同机宝塔域名站点的反代目标：http://127.0.0.1:${PUBLIC_PORT}
首次访问时，请按 Sub2API 官方设置向导配置数据库、Redis 和管理员账号。
EOF
)
touch "$STATE/complete"
ok "安装完成。Sub2API：$PUBLIC_ORIGIN/  无限画布：$PUBLIC_ORIGIN/canvas/"
log "首次访问时，请完成 Sub2API 设置向导。部署信息保存在 $STATE/install-info"
log "域名启用 HTTPS 后，把整站反代到 http://127.0.0.1:$PUBLIC_PORT"
warn "IP 测试时请仅向自己的来源 IP 放行 TCP $PUBLIC_PORT；域名上线后可关闭该端口的公网访问。"
