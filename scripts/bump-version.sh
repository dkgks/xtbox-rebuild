#!/usr/bin/env bash
# 版本号一把改完：Info.plist（唯一真源）/ project.pbxproj / project.yml
# 用法：scripts/bump-version.sh 2.1 27
#       scripts/bump-version.sh            # 只读检查三处是否一致
# 依赖：bash + python3（plist 用 plistlib 读写，Mac/Linux 通用，不依赖 PlistBuddy）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PLIST="$ROOT/XiaoteBox/Resources/Info.plist"
export PBX="$ROOT/XiaoteBox.xcodeproj/project.pbxproj"
export YML="$ROOT/project.yml"

show() {
python3 - <<'PY'
import os, plistlib, re
plist, pbx, yml = os.environ['PLIST'], os.environ['PBX'], os.environ['YML']
with open(plist, 'rb') as f:
    info = plistlib.load(f)
short, build = info['CFBundleShortVersionString'], str(info['CFBundleVersion'])
def grab(path, key):
    pat = re.compile(rf'{key} = ([^;]+);')
    m = pat.search(open(path, encoding='utf-8').read())
    return m.group(1).strip().strip('"') if m else '?'
def grab_yml(path, key):
    pat = re.compile(rf'^\s*{key}:\s*"?([^"\n]*)"?', re.M)
    m = pat.search(open(path, encoding='utf-8').read())
    return m.group(1).strip() if m else '?'
pbx_s, pbx_b = grab(pbx, 'MARKETING_VERSION'), grab(pbx, 'CURRENT_PROJECT_VERSION')
yml_s, yml_b = grab_yml(yml, 'MARKETING_VERSION'), grab_yml(yml, 'CURRENT_PROJECT_VERSION')
print(f'Info.plist      : {short} ({build})   ← 真源')
print(f'project.pbxproj : {pbx_s} ({pbx_b})')
print(f'project.yml     : {yml_s} ({yml_b})')
ok = short == pbx_s == yml_s and build == pbx_b == yml_b
print('一致性：' + ('✅ 全部一致' if ok else '❌ 有漂移'))
PY
}

if [ "${1:-}" = "--check" ]; then
  OUT="$(show)"
  echo "$OUT"
  case "$OUT" in
    *"✅"*) exit 0 ;;
    *) echo "::error::版本号漂移，跑 scripts/bump-version.sh <版本> <构建号> 对齐" >&2; exit 1 ;;
  esac
fi

if [ $# -eq 0 ]; then
  show
  echo '---'
  echo '要改：scripts/bump-version.sh <版本> <构建号>'
  exit 0
fi

[ $# -eq 2 ] || { echo "用法：$0 <版本> <构建号>   例：$0 2.1 27" >&2; exit 2; }
NEW_SHORT="$1"
NEW_BUILD="$2"

[[ "$NEW_SHORT" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "版本号格式不对：$NEW_SHORT" >&2; exit 2; }
[[ "$NEW_BUILD" =~ ^[0-9]+$ ]] || { echo "构建号必须是整数：$NEW_BUILD" >&2; exit 2; }

STAMP="$(date +%Y%m%d-%H%M%S)"
BAK="$ROOT/.version-backup-$STAMP"
mkdir -p "$BAK"
cp "$PLIST" "$PBX" "$YML" "$BAK/"

export NEW_SHORT NEW_BUILD
python3 - <<'PY'
import os, plistlib, re
plist, pbx, yml = os.environ['PLIST'], os.environ['PBX'], os.environ['YML']
ns, nb = os.environ['NEW_SHORT'], os.environ['NEW_BUILD']

with open(plist, 'rb') as f:
    info = plistlib.load(f)
info['CFBundleShortVersionString'] = ns
info['CFBundleVersion'] = nb
with open(plist, 'wb') as f:
    plistlib.dump(info, f, sort_keys=False)

s = open(pbx, encoding='utf-8').read()
# 按块处理：只改 App target（PRODUCT_BUNDLE_IDENTIFIER = cn.yige5d.xt;）的配置块，
# UI 测试 target（cn.yige5d.xt.ui-tests）保持 1.0/1 不动。
BUNDLE = 'cn.yige5d.xt;'
parts = re.split(r'(?=isa = XCBuildConfiguration;)', s)
out = []
touched = 0
for chunk in parts:
    if BUNDLE in chunk:
        chunk2 = re.sub(r'(MARKETING_VERSION = )[^;]+;', r'\g<1>' + ns + ';', chunk)
        chunk2 = re.sub(r'(CURRENT_PROJECT_VERSION = )[^;]+;', r'\g<1>' + nb + ';', chunk2)
        if chunk2 != chunk:
            touched += 1
        out.append(chunk2)
    else:
        out.append(chunk)
if touched != 2:
    raise SystemExit(f'预期改到 2 个 App 配置块（Debug/Release），实际 {touched}；已中止，检查 pbxproj')
open(pbx, 'w', encoding='utf-8').write(''.join(out))
print(f'pbxproj：改了 {touched} 个 App 配置块')

y = open(yml, encoding='utf-8').read()
# project.yml 里 App target 在前、UI 测试 target 在后；只改 App target 的第一处。
y = re.sub(r'^(\s*MARKETING_VERSION:).*$', r'\1 "' + ns + '"', y, count=1, flags=re.M)
y = re.sub(r'^(\s*CURRENT_PROJECT_VERSION:).*$', r'\1 "' + nb + '"', y, count=1, flags=re.M)
open(yml, 'w', encoding='utf-8').write(y)
print('三处已写入')
PY

show
echo "备份：$BAK"
