#!/usr/bin/env python3
"""从 XiaoteBox/UI/ContentView+Components.swift 生成网页版设计令牌。

源（唯一真源）：
  enum Theme      语义色，每色四种取值（明 / 暗 / 明-高对比 / 暗-高对比）
  enum AppLayout  布局常量

产物（都在 web/src/）：
  tokens.json   供 JS 读
  styles/tokens.css  CSS 变量：--xt-<名>，含明暗与高对比三套

用法：
  python3 web/tools/gen_tokens.py           写入
  python3 web/tools/gen_tokens.py --check   只比对，不一致退出 1
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]  # web/
REPO = ROOT.parent
SRC = REPO / "XiaoteBox/UI/ContentView+Components.swift"
OUT_JSON = ROOT / "src/tokens.json"
OUT_CSS = ROOT / "src/styles/tokens.css"

ADAPTIVE = re.compile(
    r"static let (\w+) = adaptive\((0x[0-9A-Fa-f]{6}), (0x[0-9A-Fa-f]{6})"
    r"(?:, highLight: (0x[0-9A-Fa-f]{6}), highDark: (0x[0-9A-Fa-f]{6}))?\)"
)
FIXED = re.compile(
    r"static let (\w+) = Color\(red: (\d+) / 255, green: (\d+) / 255, blue: (\d+) / 255\)"
)
LAYOUT = re.compile(r"static let (\w+): CGFloat = (\d+(?:\.\d+)?)\b")


def parse(text):
    tokens = {}
    for m in ADAPTIVE.finditer(text):
        name, light, dark, hl, hd = m.groups()
        tokens[name] = {
            "light": light.upper().replace("0X", "#"),
            "dark": dark.upper().replace("0X", "#"),
            "highLight": (hl or light).upper().replace("0X", "#"),
            "highDark": (hd or dark).upper().replace("0X", "#"),
        }
    for m in FIXED.finditer(text):
        name, r, g, b = m.groups()
        d = {
            "light": "#%02X%02X%02X" % (int(r), int(g), int(b)),
            "dark": "#%02X%02X%02X" % (int(r), int(g), int(b)),
            "highLight": "#%02X%02X%02X" % (int(r), int(g), int(b)),
            "highDark": "#%02X%02X%02X" % (int(r), int(g), int(b)),
        }
        tokens[name] = d
    layout = {}
    for m in LAYOUT.finditer(text):
        v = float(m.group(2))
        layout[m.group(1)] = int(v) if v.is_integer() else v
    return tokens, layout


def build():
    tokens, layout = parse(SRC.read_text(encoding="utf-8"))
    if len(tokens) < 14:
        raise SystemExit(f"令牌解析异常，只取到 {len(tokens)} 个：{sorted(tokens)}")
    if not {"pageInset", "cardInset", "maximumWidth", "minimumHitSize"} <= set(layout):
        raise SystemExit(f"布局常量不全：{layout}")
    return tokens, layout


# Swift 的 PrimaryButtonStyle 用 Color.white 作主按钮文字色；这里同样固化为令牌，
# 保证 base.css 里不出现字面色值。
ON_PRIMARY = {"light": "#FFFFFF", "dark": "#FFFFFF", "highLight": "#FFFFFF", "highDark": "#FFFFFF"}


def css(tokens, layout):
    def block(sel, key):
        lines = [f"{sel} {{"]
        for name, v in tokens.items():
            lines.append(f"  --xt-{kebab(name)}: {v[key]};")
        lines.append(f"  --xt-on-primary: {ON_PRIMARY[key]};")
        for name, v in layout.items():
            lines.append(f"  --xt-{kebab(name)}: {v}px;")
        if key in ("light", "highLight"):
            lines.append("  color-scheme: light;")
        else:
            lines.append("  color-scheme: dark;")
        lines.append("}")
        return "\n".join(lines)

    return (
        "/* 由 web/tools/gen_tokens.py 从 XiaoteBox/UI/ContentView+Components.swift 生成，勿手改。\n"
        "   Theme 的每个语义色有明/暗/明-高对比/暗-高对比四种取值，这里映射成 CSS 变量。 */\n\n"
        + block(":root", "light")
        + "\n\n@media (prefers-color-scheme: dark) {\n"
        + indent(block(":root", "dark"))
        + "\n}\n\n@media (prefers-contrast: more) {\n"
        + indent(block(":root", "highLight"))
        + "\n}\n\n@media (prefers-color-scheme: dark) and (prefers-contrast: more) {\n"
        + indent(block(":root", "highDark"))
        + "\n}\n"
    )


def indent(text):
    return "\n".join("  " + ln if ln else ln for ln in text.splitlines())


def kebab(name):
    return re.sub(r"(?<!^)(?=[A-Z])", "-", name).lower()


def main():
    check = "--check" in sys.argv
    tokens, layout = build()
    data = {
        "generatedBy": "web/tools/gen_tokens.py",
        "source": "XiaoteBox/UI/ContentView+Components.swift",
        "theme": tokens,
        "layout": layout,
    }
    js = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    cs = css(tokens, layout)

    if check:
        ok = True
        for path, want in ((OUT_JSON, js), (OUT_CSS, cs)):
            if not path.is_file():
                print(f"::error::缺少 {path.relative_to(REPO)}")
                ok = False
            elif path.read_text(encoding="utf-8") != want:
                print(f"::error::{path.relative_to(REPO)} 与 Swift 令牌不一致，请重跑 gen_tokens.py")
                ok = False
        if not ok:
            sys.exit(1)
        print(f"令牌一致：{len(tokens)} 个语义色 / {len(layout)} 个布局常量")
        return

    OUT_JSON.parent.mkdir(parents=True, exist_ok=True)
    OUT_JSON.write_text(js, encoding="utf-8")
    OUT_CSS.parent.mkdir(parents=True, exist_ok=True)
    OUT_CSS.write_text(cs, encoding="utf-8")
    print(f"已写入 src/tokens.json 与 src/styles/tokens.css：{len(tokens)} 色 / {len(layout)} 布局常量")


if __name__ == "__main__":
    main()
