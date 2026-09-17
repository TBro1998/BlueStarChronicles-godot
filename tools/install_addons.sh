#!/usr/bin/env bash
# 《蓝星纪》第三方插件安装脚本
#
# 子模块记录固定提交；实际插件位于 addons/，原生 Voxel 扩展仍从发布包复原。
#
# 用法（在 git-bash 或 Linux 下，于项目根目录执行）：
#   bash tools/install_addons.sh            # 复原固定版本子模块插件，补装 Voxel
#   bash tools/install_addons.sh --force    # 同上，并重装 Voxel（不重置子模块）
#
# 网络说明：部分网络环境直连 github.com 会被阻断（api.github.com / codeload.github.com 通常可用）。
# 脚本会按下面的顺序自动降级，也可以自己指定镜像：
#   BSC_GH_PROXY=https://gh-proxy.com bash tools/install_addons.sh --force

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE="${BSC_CACHE_DIR:-$ROOT/.cache/addons}"
VOXEL_TAG="${BSC_VOXEL_TAG:-v1.7x}"
VOXEL_ZIP="GodotVoxelExtension.zip"
FORCE=0

if [[ "${1:-}" == "--force" ]]; then FORCE=1; fi

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$CACHE"

# ---------- 工具探测 ----------
PY=""
for c in python python3 py; do
  if command -v "$c" >/dev/null 2>&1; then PY="$c"; break; fi
done
[[ -n "$PY" ]] || die "需要 python 来解压压缩包"

unzip_into() { # $1=zip  $2=目标目录  $3=1 表示去掉压缩包最外层的单层目录
  "$PY" - "$1" "$2" "${3:-0}" <<'EOF'
import sys, zipfile, pathlib
src, dst, strip_top = sys.argv[1], sys.argv[2], sys.argv[3] == '1'
with zipfile.ZipFile(src) as z:
    names = z.namelist()
    strip = ''
    if strip_top:
        tops = {n.split('/')[0] for n in names if '/' in n}
        # 只有整个包都包在同一个顶层目录里时才剥它
        if len(tops) == 1 and not any(n for n in names if '/' not in n):
            strip = tops.pop() + '/'
    for info in z.infolist():
        if info.is_dir():
            continue
        rel = info.filename[len(strip):] if strip and info.filename.startswith(strip) else info.filename
        if not rel:
            continue
        out = pathlib.Path(dst) / rel
        out.parent.mkdir(parents=True, exist_ok=True)
        with z.open(info) as fh, open(out, 'wb') as w:
            w.write(fh.read())
print('extracted', len(names), 'entries')
EOF
}

# 依次尝试：直连 -> 用户指定的镜像 -> 常见公共镜像
download() { # $1=url  $2=输出文件
  local url="$1" out="$2"
  if [[ -s "$out" ]]; then
    ok "已缓存 $(basename "$out")"
    return 0
  fi
  local candidates=("$url")
  [[ -n "${BSC_GH_PROXY:-}" ]] && candidates+=("${BSC_GH_PROXY%/}/$url")
  candidates+=("https://gh-proxy.com/$url" "https://ghfast.top/$url")
  for u in "${candidates[@]}"; do
    log "下载 $u"
    if curl -fL --retry 3 --retry-delay 2 --retry-all-errors \
            --connect-timeout 20 -m 1800 -o "$out.part" "$u"; then
      mv "$out.part" "$out"
      ok "$(basename "$out")  $(du -h "$out" | cut -f1)"
      return 0
    fi
    warn "失败，换下一个源"
    rm -f "$out.part"
  done
  die "全部下载源都失败，试试 BSC_GH_PROXY=https://gh-proxy.com"
}

# ---------- 1. Voxel Tools GDExtension ----------
install_voxel() {
  local target="$ROOT/addons/zylann.voxel"
  if [[ -d "$target" && $FORCE -eq 0 ]]; then
    ok "Voxel Tools 已存在，跳过（--force 可重装）"
    return 0
  fi
  log "安装 Voxel Tools GDExtension ($VOXEL_TAG)"
  if [[ $FORCE -eq 1 ]]; then rm -rf "$target"; fi
  download "https://github.com/Zylann/godot_voxel/releases/download/$VOXEL_TAG/$VOXEL_ZIP" \
           "$CACHE/$VOXEL_TAG-$VOXEL_ZIP"
  # 官方包的条目已经是 addons/zylann.voxel/... ，直接铺到项目根，不要剥层
  unzip_into "$CACHE/$VOXEL_TAG-$VOXEL_ZIP" "$ROOT" 0
  [[ -f "$target/voxel.gdextension" ]] || die "解压后找不到 addons/zylann.voxel/voxel.gdextension"
  ok "Voxel Tools -> addons/zylann.voxel"
}

# ---------- 2. Git submodule addons ----------
# Never use --remote or --force: retain pinned commits and local source edits.
git -C "$ROOT" submodule update --init
install_voxel

cat <<'EOF'

------------------------------------------------------------------
插件安装完成。接下来：

1) 确认 project.godot 的 [autoload] 里有：
     Nakama="*res://addons/com.heroiclabs.nakama/Nakama.gd"

2) 起 Nakama 服务端：
     docker compose -f server/nakama/docker-compose.yml up -d

3) 自检（两条都要通过）：
     godot --headless --path . --script res://tools/verify_setup.gd
     godot --headless --path . --script res://tools/verify_nakama_live.gd

4) 用 Godot 编辑器打开项目一次，让它导入 addons/zylann.voxel/editor/icons。
------------------------------------------------------------------
EOF
