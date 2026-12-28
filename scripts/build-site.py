#!/usr/bin/env python3
"""Deterministic static site builder for Qingzhou's docs/ website (Taste Skill 2.6).

Single source of truth:
  - docs/*.md (17 public documents) -> docs/*.html + docs/docs.html
  - Shared design layer: docs/site/{font.css, OFL.txt, menu.css, menu.js, site.css, site.js}

Usage:
  python3 scripts/build-site.py              # Regenerate docs/*.html and docs/docs.html
  python3 scripts/build-site.py --check      # Exit non-zero if any generated file drifts
  python3 scripts/build-site.py --self-test  # Run unit tests for parser, slugs, and link rewriting
"""

from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import argparse
from dataclasses import dataclass
import html
import pathlib
import posixpath
import re
from typing import Sequence

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCS_DIR = REPO_ROOT / "docs"
GITHUB_BLOB_BASE = "https://github.com/qingzhou-app/qingzhou/blob/main/"


@dataclass(frozen=True)
class DocEntry:
    filename: str
    group_id: str
    title_zh: str
    title_en: str
    desc_zh: str
    desc_en: str

    @property
    def html_name(self) -> str:
        return self.filename[:-3] + ".html"


@dataclass(frozen=True)
class DocGroup:
    group_id: str
    title_zh: str
    title_en: str
    desc_zh: str
    desc_en: str


GROUPS: tuple[DocGroup, ...] = (
    DocGroup(
        "start",
        "编译与上手",
        "Build & Start",
        "本地签名编译、库接入与参与贡献方式。",
        "Local signing, Swift package integration, and contributing.",
    ),
    DocGroup(
        "selection",
        "测速与择优",
        "Latency & Selection",
        "经代理延迟原理、四维评分、决策回放与故障切换。",
        "Proxied latency, 4D scoring, decision replay, and failover.",
    ),
    DocGroup(
        "routing",
        "架构、路由与分流",
        "Architecture & Routing",
        "进程隔离、macOS 双出口多跳、双栈 DNS、IPv6 与 QUIC 边界。",
        "Process isolation, split-exit multi-hop, DNS, IPv6, and QUIC.",
    ),
    DocGroup(
        "ops",
        "排障与隐私",
        "Diagnostics & Privacy",
        "iOS 真机日志采集方法与中英双语隐私政策。",
        "Device diagnostics capture and bilingual privacy policy.",
    ),
)

PUBLIC_DOCS: tuple[DocEntry, ...] = (
    # Group 1: start
    DocEntry(
        "BUILD.md",
        "start",
        "编译与本地签名指南",
        "Build & Local Signing",
        "LibXray 构建、XcodeGen 生成、iOS/macOS 真机签名与隧道扩展配置步骤。",
        "LibXray setup, XcodeGen, device signing, and Packet Tunnel configuration.",
    ),
    DocEntry(
        "USAGE.md",
        "start",
        "使用指南与库接入",
        "Usage & Library Guide",
        "作为 Swift Package 模块解析节点、拉取订阅、规则匹配与测速调用示例。",
        "Parse nodes, refresh subscriptions, match rules, and probe latency from Swift.",
    ),
    DocEntry(
        "CONTRIBUTING.md",
        "start",
        "参与贡献",
        "Contributing",
        "代码提交规范、测试要求与提交 Pull Request 前的检查清单。",
        "Code conventions, test requirements, and pull request checklist.",
    ),
    # Group 2: selection
    DocEntry(
        "why-qingzhou.md",
        "selection",
        "省流量、稳、顺手：轻舟做了什么",
        "Save Data, Stay Stable, Feel Effortless",
        "倍率成本感知、被动带宽观测与扩展级定时断连背后的工程取舍。",
        "Multiplier-aware scoring, passive bandwidth tracking, and extension timers.",
    ),
    DocEntry(
        "proxied-latency.md",
        "selection",
        "经代理延迟：为什么直连测速在骗你",
        "Proxied Latency: Why TCP Ping Lies",
        "对比 TCP 握手延迟与隧道内端到端实测，识别绕路出口与假活节点。",
        "Why direct TCP pings miss detours and dead credentials inside the tunnel.",
    ),
    DocEntry(
        "NODE-SCORING.md",
        "selection",
        "四维节点打分与预算设计",
        "4D Node Scoring & Budget",
        "延迟、稳定性、带宽与倍率权重模型，以及定时测速预算边界。",
        "Latency, stability, bandwidth, multiplier weights, and probe budgets.",
    ),
    DocEntry(
        "NODE-SELECTION.md",
        "selection",
        "节点选择策略",
        "Node Selection Strategy",
        "三档择优预设、黏性防抖与运行中热切决策说明。",
        "Three scoring presets, hysteresis, and live hot-switching logic.",
    ),
    DocEntry(
        "SELECTION-REPLAY.md",
        "selection",
        "完整决策场景回放",
        "Selection Decision Replay",
        "使用匿名场景 JSON 回放 App 选路编排并核对恢复间隔与请求成本。",
        "Replay anonymized selection scenarios and inspect recovery and cost.",
    ),
    DocEntry(
        "FAILOVER.md",
        "selection",
        "断线感知与故障切换",
        "Failover & Recovery",
        "心跳探测、冷却退避与自动切线告警的行为边界。",
        "Heartbeat probing, cooldown backoff, and failover alert behavior.",
    ),
    # Group 3: routing
    DocEntry(
        "ARCHITECTURE.md",
        "routing",
        "模块隔离与进程架构",
        "Architecture & Module Isolation",
        "主 App 与 85MB Go 运行时隔离方案及 App Group 跨进程通信结构。",
        "Main app vs Go runtime isolation and App Group IPC boundaries.",
    ),
    DocEntry(
        "SPLIT-EXIT.md",
        "routing",
        "macOS 双出口多跳分流",
        "macOS Dual-Exit Multi-Hop",
        "国内直连与海外链式转发架构、pf 防火墙守护及出口时区联动。",
        "Domestic direct vs overseas hop-to-exit chains, pf guard, and timezone sync.",
    ),
    DocEntry(
        "DNS.md",
        "routing",
        "DNS 与防污染设计",
        "DNS & Leak Prevention",
        "双栈 FakeDNS 分层、按域名分流与公共上游强制直连机制。",
        "Dual-stack FakeDNS layering, domain-split DNS, and direct upstream queries.",
    ),
    DocEntry(
        "IPV6.md",
        "routing",
        "IPv6 双栈与纯 v6 边界",
        "IPv6 Dual-Stack Boundaries",
        "修改 DNS 或 FakeDNS 前必读的 IPv6 探测与路由兼容边界。",
        "IPv6 probing and routing boundaries to review before changing DNS.",
    ),
    DocEntry(
        "QUIC.md",
        "routing",
        "智能 QUIC 策略",
        "Smart QUIC Policy",
        "UDP 443 阻断、Hysteria2 HTTP/3 兼容与三档切换策略。",
        "UDP 443 handling, Hysteria2 HTTP/3 compatibility, and three-tier policy.",
    ),
    DocEntry(
        "DOMAIN-TRAFFIC.md",
        "routing",
        "域名流量账本",
        "Domain Traffic Ledger",
        "会话、日度与月度域名流量统计存储结构与裁剪边界。",
        "Session, daily, and monthly domain traffic accounting and pruning.",
    ),
    # Group 4: ops
    DocEntry(
        "IOS-LOGS.md",
        "ops",
        "iOS 真机调试日志抓取",
        "iOS Device Log Capture",
        "开发版验收快照与真机 syslog 诊断日志获取流程。",
        "Debug acceptance snapshots and real-device syslog collection steps.",
    ),
    DocEntry(
        "PRIVACY.md",
        "ops",
        "隐私政策（中英双语）",
        "Privacy Policy (ZH / EN)",
        "本地数据存储范围、个人 iCloud Drive 配置同步与远程控制加密说明。",
        "Local storage scope, personal iCloud Drive sync, and remote control encryption.",
    ),
)

PUBLIC_MD_SET = {entry.filename for entry in PUBLIC_DOCS}
GROUP_BY_ID = {g.group_id: g for g in GROUPS}
FRONTMATTER_RE = re.compile(r"\A---\s*\n(.*?)\n---\s*\n", re.DOTALL)
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
FENCE_RE = re.compile(r"^(`{3,}|~{3,})\s*([^\s`~]*)\s*$")
HR_RE = re.compile(r"^\s*([-*_])(?:\s*\1){2,}\s*$")
UL_RE = re.compile(r"^(\s*)([-*+])\s+(.*)$")
OL_RE = re.compile(r"^(\s*)(\d+)\.\s+(.*)$")
TASK_RE = re.compile(r"^\[([ xX])\]\s+(.*)$")
TABLE_SEP_RE = re.compile(r"^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*:?-{3,}:?\s*\|?\s*$")
TABLE_SINGLE_SEP_RE = re.compile(r"^\s*\|?\s*:?-{3,}:?\s*\|?\s*$")

INLINE_TOKEN_RE = re.compile(
    r"(`[^`]+`)"
    r"|(!\[[^\]]*\]\([^)]+\))"
    r"|(\[(?:[^\]]|`[^`]+`)+\]\([^)]+\))"
    r"|(\*\*[^*]+\*\*)"
    r"|(~~[^~]+~~)"
    r"|(?<!\*)\*([^*\n]+)\*(?!\*)"
    r"|<(https?://[^>]+)>"
)


def parse_frontmatter(text: str) -> tuple[dict[str, str], str]:
    match = FRONTMATTER_RE.match(text)
    if not match:
        return {}, text
    meta: dict[str, str] = {}
    for line in match.group(1).splitlines():
        if ":" not in line:
            continue
        key, val = line.split(":", 1)
        meta[key.strip().lower()] = val.strip().strip("\"'")
    return meta, text[match.end() :]


def strip_md_inline_text(raw: str) -> str:
    s = re.sub(r"`([^`]+)`", r"\1", raw)
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    s = re.sub(r"[*_~]", "", s)
    return s.strip()


def slugify_heading(raw_title: str, seen: dict[str, int]) -> str:
    plain = strip_md_inline_text(raw_title).lower()
    # Keep ASCII word chars, CJK chars, digits, spaces, and hyphens; drop punctuation like （）/`/:
    cleaned_chars: list[str] = []
    for ch in plain:
        if ch.isalnum() or ch in (" ", "-", "_"):
            cleaned_chars.append(ch)
        elif ch in ("/", "·", "."):
            cleaned_chars.append("-")
    slug = re.sub(r"[\s-]+", "-", "".join(cleaned_chars)).strip("-")
    if not slug:
        slug = "section"
    count = seen.get(slug, 0)
    seen[slug] = count + 1
    return slug if count == 0 else f"{slug}-{count}"


def rewrite_link(raw_url: str, current_md: str) -> tuple[str, bool]:
    """Rewrite relative links for static docs/ output.

    Returns (final_url, is_external_blank).
    """
    url = raw_url.strip()
    if url.startswith(("http://", "https://", "mailto:", "tel:")):
        return url, url.startswith(("http://", "https://"))
    if url.startswith("#"):
        return url, False

    if "#" in url:
        path_part, anchor = url.split("#", 1)
        anchor_suffix = f"#{anchor}"
    else:
        path_part, anchor_suffix = url, ""

    norm = posixpath.normpath(posixpath.join(posixpath.dirname(current_md), path_part))
    if norm.startswith("../"):
        repo_path = posixpath.normpath(posixpath.join("docs", norm))
        return f"{GITHUB_BLOB_BASE}{repo_path}{anchor_suffix}", True

    if norm == "index.html":
        return f"index.html{anchor_suffix}", False

    if norm in PUBLIC_MD_SET:
        return f"{norm[:-3]}.html{anchor_suffix}", False

    if norm.endswith(".html") and (DOCS_DIR / norm).is_file():
        return f"{norm}{anchor_suffix}", False

    # Excluded internal docs (e.g., S2-TESTING.md) or fixture JSON files -> GitHub source
    return f"{GITHUB_BLOB_BASE}docs/{norm}{anchor_suffix}", True


def render_inline(text: str, current_md: str) -> str:
    out: list[str] = []
    pos = 0
    for m in INLINE_TOKEN_RE.finditer(text):
        if m.start() > pos:
            out.append(html.escape(text[pos : m.start()]))
        code_tok, img_tok, link_tok, bold_tok, strike_tok, italic_tok, auto_url = m.groups()
        if code_tok is not None:
            out.append(f"<code>{html.escape(code_tok[1:-1])}</code>")
        elif img_tok is not None:
            im = re.match(r"^!\[([^\]]*)\]\(([^)]+)\)$", img_tok)
            if im:
                alt_txt, src = im.group(1), im.group(2)
                rewritten, _ = rewrite_link(src, current_md)
                out.append(
                    f'<img src="{html.escape(rewritten, quote=True)}" '
                    f'alt="{html.escape(alt_txt, quote=True)}" loading="lazy">'
                )
        elif link_tok is not None:
            lm = re.match(r"^\[((?:[^\]]|`[^`]+`)+)\]\(([^)]+)\)$", link_tok)
            if lm:
                label_raw, href = lm.group(1), lm.group(2)
                rewritten, is_ext = rewrite_link(href, current_md)
                label_html = render_inline(label_raw, current_md)
                ext_attrs = ' target="_blank" rel="noopener noreferrer"' if is_ext else ""
                out.append(
                    f'<a href="{html.escape(rewritten, quote=True)}"{ext_attrs}>{label_html}</a>'
                )
        elif bold_tok is not None:
            out.append(f"<strong>{render_inline(bold_tok[2:-2], current_md)}</strong>")
        elif strike_tok is not None:
            out.append(f"<del>{render_inline(strike_tok[2:-2], current_md)}</del>")
        elif italic_tok is not None:
            out.append(f"<em>{render_inline(italic_tok, current_md)}</em>")
        elif auto_url is not None:
            safe = html.escape(auto_url, quote=True)
            out.append(f'<a href="{safe}" target="_blank" rel="noopener noreferrer">{safe}</a>')
        pos = m.end()
    if pos < len(text):
        out.append(html.escape(text[pos:]))
    return "".join(out)


def split_table_row(line: str) -> list[str]:
    stripped = line.strip()
    if stripped.startswith("|"):
        stripped = stripped[1:]
    if stripped.endswith("|"):
        stripped = stripped[:-1]
    cells: list[str] = []
    buf: list[str] = []
    in_code = False
    i = 0
    while i < len(stripped):
        ch = stripped[i]
        if ch == "`":
            in_code = not in_code
            buf.append(ch)
        elif ch == "\\" and i + 1 < len(stripped) and stripped[i + 1] == "|":
            buf.append("|")
            i += 1
        elif ch == "|" and not in_code:
            cells.append("".join(buf).strip())
            buf = []
        else:
            buf.append(ch)
        i += 1
    cells.append("".join(buf).strip())
    return cells


def is_ascii_diagram(lang: str, code: str) -> bool:
    if lang.lower() in ("text", "txt", "ascii", "diagram"):
        return True
    if not lang and any(ch in code for ch in ("┌", "└", "│", "─", "┬", "┴", "├", "┤", "▼", "▶", "⟶")):
        return True
    return False


def render_markdown(md_text: str, current_md: str) -> tuple[dict[str, str], str, list[tuple[int, str, str]]]:
    """Render Markdown to HTML and return (frontmatter, html_body, toc_entries)."""
    meta, body = parse_frontmatter(md_text)
    lines = body.replace("\r\n", "\n").splitlines()
    n = len(lines)
    i = 0
    parts: list[str] = []
    toc: list[tuple[int, str, str]] = []
    seen_slugs: dict[str, int] = {}
    code_seq = 0

    def render_list(start_idx: int) -> tuple[str, int]:
        first_m_ul = UL_RE.match(lines[start_idx])
        first_m_ol = OL_RE.match(lines[start_idx])
        base_indent = len((first_m_ul or first_m_ol).group(1))
        list_tag = "ul" if first_m_ul else "ol"
        items_html: list[str] = []
        idx = start_idx

        while idx < n:
            line = lines[idx]
            if not line.strip():
                # Peek ahead to see if another list item at >= base_indent follows
                j = idx + 1
                while j < n and not lines[j].strip():
                    j += 1
                if j < n:
                    nxt_ul = UL_RE.match(lines[j])
                    nxt_ol = OL_RE.match(lines[j])
                    nxt_m = nxt_ul or nxt_ol
                    if nxt_m and len(nxt_m.group(1)) >= base_indent:
                        idx = j
                        continue
                break

            m_ul = UL_RE.match(line)
            m_ol = OL_RE.match(line)
            m = m_ul or m_ol
            if not m:
                break
            indent = len(m.group(1))
            if indent < base_indent:
                break
            if indent > base_indent:
                # Nested list attached to previous item
                sub_html, idx = render_list(idx)
                if items_html:
                    items_html[-1] = items_html[-1][:-5] + "\n" + sub_html + "</li>"
                else:
                    items_html.append(f"<li>{sub_html}</li>")
                continue

            item_tag = "ul" if m_ul else "ol"
            if item_tag != list_tag:
                break

            item_text = m.group(3)
            idx += 1
            # Collect wrapped continuation lines
            while idx < n:
                nxt = lines[idx]
                if not nxt.strip():
                    break
                if UL_RE.match(nxt) or OL_RE.match(nxt) or HEADING_RE.match(nxt) or FENCE_RE.match(nxt) or HR_RE.match(nxt):
                    break
                if nxt.startswith(">") or nxt.startswith("|"):
                    break
                item_text += " " + nxt.strip()
                idx += 1

            # Check for nested list immediately following
            nested_html = ""
            if idx < n:
                nxt_ul = UL_RE.match(lines[idx])
                nxt_ol = OL_RE.match(lines[idx])
                nxt_m = nxt_ul or nxt_ol
                if nxt_m and len(nxt_m.group(1)) > base_indent:
                    nested_html, idx = render_list(idx)

            task_m = TASK_RE.match(item_text)
            if task_m:
                checked = " checked" if task_m.group(1).lower() == "x" else ""
                inner = (
                    f'<input type="checkbox" disabled{checked} aria-label="清单项">'
                    f"{render_inline(task_m.group(2), current_md)}"
                )
                items_html.append(f'<li class="task-item">{inner}{nested_html}</li>')
            else:
                items_html.append(f"<li>{render_inline(item_text, current_md)}{nested_html}</li>")

        return f"<{list_tag}>\n" + "\n".join(items_html) + f"\n</{list_tag}>", idx

    while i < n:
        line = lines[i]
        if not line.strip():
            i += 1
            continue

        # Fenced code block
        fence_m = FENCE_RE.match(line)
        if fence_m:
            fence_char = fence_m.group(1)[0]
            fence_len = len(fence_m.group(1))
            lang = fence_m.group(2).strip()
            i += 1
            buf: list[str] = []
            while i < n:
                close_m = re.match(rf"^{re.escape(fence_char)}{{{fence_len},}}\s*$", lines[i])
                if close_m:
                    i += 1
                    break
                buf.append(lines[i])
                i += 1
            code_str = "\n".join(buf)
            escaped_code = html.escape(code_str)
            lang_cls = f' class="language-{html.escape(lang, quote=True)}"' if lang else ""
            if is_ascii_diagram(lang, code_str):
                parts.append(
                    f'<div class="code-wrap"><pre><code{lang_cls}>{escaped_code}</code></pre></div>'
                )
            else:
                code_seq += 1
                cid = f"code-{code_seq}"
                label = html.escape(lang or "code")
                parts.append(
                    f'<div class="code-wrap">'
                    f'<div class="code-bar"><span>{label}</span>'
                    f'<button class="qz-copy-btn" type="button" data-copy-target="{cid}">复制</button>'
                    f"</div>"
                    f'<pre id="{cid}"><code{lang_cls}>{escaped_code}</code></pre>'
                    f"</div>"
                )
            continue

        # Heading
        h_m = HEADING_RE.match(line)
        if h_m:
            level = len(h_m.group(1))
            raw_title = h_m.group(2)
            slug = slugify_heading(raw_title, seen_slugs)
            if level in (2, 3):
                toc.append((level, slug, strip_md_inline_text(raw_title)))
            parts.append(
                f'<h{level} id="{html.escape(slug, quote=True)}">'
                f"{render_inline(raw_title, current_md)}</h{level}>"
            )
            i += 1
            continue

        # Horizontal rule
        if HR_RE.match(line):
            parts.append("<hr>")
            i += 1
            continue

        # Blockquote
        if line.lstrip().startswith(">"):
            bq_lines: list[str] = []
            while i < n and lines[i].lstrip().startswith(">"):
                stripped = re.sub(r"^\s*>\s?", "", lines[i])
                bq_lines.append(stripped)
                i += 1
            _, inner_html, _ = render_markdown("\n".join(bq_lines), current_md)
            parts.append(f"<blockquote>\n{inner_html}\n</blockquote>")
            continue

        # GFM Table
        if "|" in line and i + 1 < n and (
            TABLE_SEP_RE.match(lines[i + 1]) or ("|" in lines[i + 1] and TABLE_SINGLE_SEP_RE.match(lines[i + 1]))
        ):
            headers = split_table_row(line)
            i += 2
            rows: list[list[str]] = []
            while i < n and lines[i].strip() and "|" in lines[i]:
                rows.append(split_table_row(lines[i]))
                i += 1
            thead = "".join(f"<th>{render_inline(c, current_md)}</th>" for c in headers)
            tbody_rows = []
            for row in rows:
                padded = row + [""] * max(0, len(headers) - len(row))
                tds = "".join(f"<td>{render_inline(c, current_md)}</td>" for c in padded[: len(headers)])
                tbody_rows.append(f"<tr>{tds}</tr>")
            parts.append(
                '<div class="table-scroll"><table>'
                f"<thead><tr>{thead}</tr></thead>"
                f"<tbody>{''.join(tbody_rows)}</tbody>"
                "</table></div>"
            )
            continue

        # List
        if UL_RE.match(line) or OL_RE.match(line):
            list_html, i = render_list(i)
            parts.append(list_html)
            continue

        # Paragraph
        para_lines = [line.strip()]
        i += 1
        while i < n and lines[i].strip():
            nxt = lines[i]
            if (
                HEADING_RE.match(nxt)
                or FENCE_RE.match(nxt)
                or HR_RE.match(nxt)
                or UL_RE.match(nxt)
                or OL_RE.match(nxt)
                or nxt.lstrip().startswith(">")
            ):
                break
            if "|" in nxt and i + 1 < n and TABLE_SEP_RE.match(lines[i + 1]):
                break
            para_lines.append(nxt.strip())
            i += 1
        joined = " ".join(para_lines)
        parts.append(f"<p>{render_inline(joined, current_md)}</p>")

    return meta, "\n".join(parts), toc


def render_header(active: str = "docs") -> str:
    docs_cur = ' aria-current="page"' if active == "docs" else ""
    privacy_cur = ' aria-current="page"' if active == "privacy" else ""
    return (
        '<header class="qz-header">\n'
        '  <div class="qz-header-inner">\n'
        '    <a class="qz-brand" href="index.html" aria-label="轻舟 Qingzhou 首页">\n'
        '      <img src="icon/qingzhou-jinghai-blue.svg" alt="" width="30" height="30">\n'
        '      <span>轻舟 <span class="qz-brand-en">Qingzhou</span></span>\n'
        '    </a>\n'
        '    <nav class="qz-nav" data-ts-menu="导航" aria-label="站点导航">\n'
        '      <a href="index.html#showcase" data-zh="实机演示" data-en="Demo">实机演示</a>\n'
        '      <a href="index.html#selection" data-zh="测速选路" data-en="Selection">测速选路</a>\n'
        '      <a href="index.html#build" data-zh="源码构建" data-en="Build">源码构建</a>\n'
        f'      <a href="docs.html"{docs_cur} data-zh="文档" data-en="Docs">文档</a>\n'
        f'      <a href="PRIVACY.html"{privacy_cur} data-zh="隐私" data-en="Privacy">隐私</a>\n'
        '      <a href="https://github.com/qingzhou-app/qingzhou" target="_blank" rel="noopener noreferrer">GitHub</a>\n'
        '    </nav>\n'
        '    <div class="qz-tools">\n'
        '      <button id="langToggle" class="qz-tool-btn" type="button" aria-label="Switch to English">EN</button>\n'
        '      <button id="themeToggle" class="qz-tool-btn" type="button" aria-label="切换到浅色主题" aria-pressed="false">\n'
        '        <svg id="themeIcon" width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">\n'
        '          <circle cx="12" cy="12" r="4"></circle>\n'
        '          <path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"></path>\n'
        '        </svg>\n'
        '      </button>\n'
        '    </div>\n'
        '  </div>\n'
        '</header>'
    )


def render_footer() -> str:
    return (
        '<footer class="qz-footer">\n'
        '  <div class="wrap">\n'
        '    <div class="qz-footer-row">\n'
        '      <div><span class="qz-footer-brand">轻舟 · Qingzhou</span> '
        '<span data-zh="原生 iOS 与 macOS 网络代理客户端" data-en="Native iOS &amp; macOS Proxy Client">原生 iOS 与 macOS 网络代理客户端</span></div>\n'
        '      <div class="qz-footer-links">\n'
        '        <a href="docs.html" data-zh="文档中心" data-en="Docs">文档中心</a>\n'
        '        <a href="ARCHITECTURE.html" data-zh="架构" data-en="Architecture">架构</a>\n'
        '        <a href="BUILD.html" data-zh="编译指南" data-en="Build">编译指南</a>\n'
        '        <a href="PRIVACY.html" data-zh="隐私政策" data-en="Privacy">隐私政策</a>\n'
        '        <a href="https://github.com/qingzhou-app/qingzhou" target="_blank" rel="noopener noreferrer">GitHub</a>\n'
        '        <a href="https://github.com/qingzhou-app/qingzhou/issues" target="_blank" rel="noopener noreferrer" data-zh="问题反馈" data-en="Issues">问题反馈</a>\n'
        '      </div>\n'
        '    </div>\n'
        '    <p class="qz-footer-legal" data-zh="MIT 开源 · Powered by xray-core (MPL-2.0)、libXray &amp; Yams · 客户端开源代码，不提供节点服务。" '
        'data-en="MIT Open Source · Powered by xray-core (MPL-2.0), libXray &amp; Yams · Client-only open source; no proxy servers provided.">'
        'MIT 开源 · Powered by xray-core (MPL-2.0)、libXray &amp; Yams · 客户端开源代码，不提供节点服务。</p>\n'
        '  </div>\n'
        '</footer>'
    )


def render_doc_page(entry: DocEntry, group_entries: Sequence[DocEntry], md_text: str) -> str:
    group = GROUP_BY_ID[entry.group_id]
    meta, body_html, toc = render_markdown(md_text, entry.filename)
    page_title = entry.title_zh
    page_desc = meta.get("description") or entry.desc_zh

    idx_in_group = next(i for i, e in enumerate(group_entries) if e.filename == entry.filename)
    prev_entry = group_entries[idx_in_group - 1] if idx_in_group > 0 else None
    next_entry = group_entries[idx_in_group + 1] if idx_in_group + 1 < len(group_entries) else None

    toc_items_html = "\n".join(
        f'<li class="toc-h{lvl}"><a href="#{html.escape(slug, quote=True)}">{html.escape(label)}</a></li>'
        for lvl, slug, label in toc
    )
    toc_mobile_html = (
        '<details class="doc-toc-mobile">\n'
        '  <summary data-zh="章节目录" data-en="On this page">章节目录</summary>\n'
        f'  <ul class="doc-toc-list" data-doc-markdown="true">\n{toc_items_html}\n  </ul>\n'
        '</details>\n'
        if toc
        else ""
    )
    toc_rail_html = (
        '<aside class="doc-toc-rail" aria-label="章节目录">\n'
        '  <p class="doc-toc-title" data-zh="本页目录" data-en="Contents">本页目录</p>\n'
        f'  <ul class="doc-toc-list" data-doc-markdown="true">\n{toc_items_html}\n  </ul>\n'
        '</aside>\n'
        if toc
        else '<div></div>\n'
    )

    pager_links: list[str] = []
    if prev_entry:
        pager_links.append(
            f'<a href="{prev_entry.html_name}">'
            '<span data-zh="← 上一篇" data-en="← Previous">← 上一篇</span>'
            f"<strong>{html.escape(prev_entry.title_zh)}</strong></a>"
        )
    if next_entry:
        pager_links.append(
            f'<a class="is-next" href="{next_entry.html_name}">'
            '<span data-zh="下一篇 →" data-en="Next →">下一篇 →</span>'
            f"<strong>{html.escape(next_entry.title_zh)}</strong></a>"
        )
    pager_html = f'<nav class="doc-pager" aria-label="同组文档导航">{"".join(pager_links)}</nav>' if pager_links else ""

    source_url = f"{GITHUB_BLOB_BASE}docs/{entry.filename}"
    active_nav = "privacy" if entry.filename == "PRIVACY.md" else "docs"

    return (
        "<!DOCTYPE html>\n"
        '<html lang="zh-Hans">\n'
        "<head>\n"
        '  <meta charset="UTF-8">\n'
        '  <meta name="viewport" content="width=device-width, initial-scale=1.0">\n'
        f"  <title>{html.escape(page_title)} — 轻舟 Qingzhou</title>\n"
        f'  <meta name="description" content="{html.escape(page_desc, quote=True)}">\n'
        '  <meta name="color-scheme" content="dark light">\n'
        '  <link rel="icon" type="image/svg+xml" href="icon/qingzhou-jinghai-blue.svg">\n'
        '  <link rel="stylesheet" href="site/font.css">\n'
        '  <link rel="stylesheet" href="site/menu.css">\n'
        '  <link rel="stylesheet" href="site/site.css">\n'
        "</head>\n"
        "<body>\n"
        f"{render_header(active=active_nav)}\n"
        '<main class="doc-shell">\n'
        '  <nav class="doc-breadcrumb" aria-label="路径">\n'
        '    <a href="index.html" data-zh="首页" data-en="Home">首页</a>\n'
        '    <span aria-hidden="true">/</span>\n'
        '    <a href="docs.html" data-zh="文档" data-en="Docs">文档</a>\n'
        '    <span aria-hidden="true">/</span>\n'
        f'    <a href="docs.html#{group.group_id}" data-zh="{html.escape(group.title_zh, quote=True)}" '
        f'data-en="{html.escape(group.title_en, quote=True)}">{html.escape(group.title_zh)}</a>\n'
        "  </nav>\n"
        '  <div class="doc-grid">\n'
        '    <div class="doc-main">\n'
        '      <header class="doc-page-header">\n'
        f'        <h1 class="doc-page-title" data-zh="{html.escape(entry.title_zh, quote=True)}" '
        f'data-en="{html.escape(entry.title_en, quote=True)}">{html.escape(entry.title_zh)}</h1>\n'
        f'        <p class="doc-page-desc" data-zh="{html.escape(entry.desc_zh, quote=True)}" '
        f'data-en="{html.escape(entry.desc_en, quote=True)}">{html.escape(entry.desc_zh)}</p>\n'
        '        <div class="doc-page-meta">\n'
        f'          <span class="mono">docs/{html.escape(entry.filename)}</span>\n'
        f'          <a href="{html.escape(source_url, quote=True)}" target="_blank" rel="noopener noreferrer" '
        'data-zh="GitHub 源文件" data-en="Source on GitHub">GitHub 源文件</a>\n'
        "        </div>\n"
        "      </header>\n"
        f"{toc_mobile_html}"
        f'      <article class="doc-prose" data-doc-markdown="true">\n{body_html}\n      </article>\n'
        f"      {pager_html}\n"
        "    </div>\n"
        f"{toc_rail_html}"
        "  </div>\n"
        "</main>\n"
        f"{render_footer()}\n"
        '<script src="site/menu.js" defer></script>\n'
        '<script src="site/site.js" defer></script>\n'
        "</body>\n"
        "</html>\n"
    )


def render_docs_index() -> str:
    sections: list[str] = []
    for group in GROUPS:
        entries = [e for e in PUBLIC_DOCS if e.group_id == group.group_id]
        rows = []
        for entry in entries:
            hay = " ".join(
                (entry.title_zh, entry.title_en, entry.desc_zh, entry.desc_en, entry.filename, group.title_zh)
            )
            rows.append(
                f'<li data-search="{html.escape(hay, quote=True)}">'
                f'<a class="docs-row-link" href="{entry.html_name}">'
                f'<span class="docs-row-title" data-zh="{html.escape(entry.title_zh, quote=True)}" '
                f'data-en="{html.escape(entry.title_en, quote=True)}">{html.escape(entry.title_zh)}</span>'
                f'<span class="docs-row-file">{html.escape(entry.filename)}</span>'
                f'<span class="docs-row-desc" data-zh="{html.escape(entry.desc_zh, quote=True)}" '
                f'data-en="{html.escape(entry.desc_en, quote=True)}">{html.escape(entry.desc_zh)}</span>'
                "</a></li>"
            )
        sections.append(
            f'<section class="docs-group" id="{group.group_id}">\n'
            '  <div class="docs-group-head">\n'
            f'    <h2 data-zh="{html.escape(group.title_zh, quote=True)}" '
            f'data-en="{html.escape(group.title_en, quote=True)}">{html.escape(group.title_zh)}</h2>\n'
            f'    <p data-zh="{html.escape(group.desc_zh, quote=True)}" '
            f'data-en="{html.escape(group.desc_en, quote=True)}">{html.escape(group.desc_zh)}</p>\n'
            "  </div>\n"
            f'  <ul class="docs-group-list">\n    ' + "\n    ".join(rows) + "\n  </ul>\n"
            "</section>"
        )

    return (
        "<!DOCTYPE html>\n"
        '<html lang="zh-Hans">\n'
        "<head>\n"
        '  <meta charset="UTF-8">\n'
        '  <meta name="viewport" content="width=device-width, initial-scale=1.0">\n'
        "  <title>文档中心 — 轻舟 Qingzhou</title>\n"
        '  <meta name="description" content="轻舟公开技术文档、编译签名指南、选路原理解析与中英双语隐私政策总览。">\n'
        '  <meta name="color-scheme" content="dark light">\n'
        '  <link rel="icon" type="image/svg+xml" href="icon/qingzhou-jinghai-blue.svg">\n'
        '  <link rel="stylesheet" href="site/font.css">\n'
        '  <link rel="stylesheet" href="site/menu.css">\n'
        '  <link rel="stylesheet" href="site/site.css">\n'
        "</head>\n"
        "<body>\n"
        f'{render_header(active="docs")}\n'
        '<main class="wrap">\n'
        '  <section class="docs-hero">\n'
        '    <h1 class="ts-title" style="font-size: clamp(2rem, 4.2vw, 3.4rem);" '
        'data-zh="轻舟文档中心" data-en="Qingzhou Documentation">轻舟文档中心</h1>\n'
        '    <p class="lead-copy" '
        'data-zh="覆盖编译签名、经代理延迟原理、双出口多跳、DNS 与 IPv6 边界、真机日志抓取及隐私政策。" '
        'data-en="Build guides, proxied-latency notes, split-exit routing, DNS/IPv6 boundaries, diagnostics, and privacy policy.">'
        '覆盖编译签名、经代理延迟原理、双出口多跳、DNS 与 IPv6 边界、真机日志抓取及隐私政策。</p>\n'
        '    <div class="docs-search-row">\n'
        '      <label class="sr-only" for="docsSearch" data-zh="筛选文档" data-en="Filter docs">筛选文档</label>\n'
        '      <input id="docsSearch" class="docs-search" type="search" '
        'placeholder="输入关键词筛选，如 DNS / 多跳 / 签名" '
        'data-zh-ph="输入关键词筛选，如 DNS / 多跳 / 签名" '
        'data-en-ph="Filter by keyword, e.g. DNS / split / signing">\n'
        f'      <span id="docsCount" class="docs-count">共 {len(PUBLIC_DOCS)} 篇</span>\n'
        "    </div>\n"
        "  </section>\n"
        '  <div class="docs-index-layout">\n'
        + "\n".join(sections)
        + '\n    <p id="docsEmpty" class="docs-empty" hidden '
        'data-zh="没有匹配的文档，请换一个关键词。" '
        'data-en="No matching documents found. Try another keyword.">没有匹配的文档，请换一个关键词。</p>\n'
        "  </div>\n"
        "</main>\n"
        f"{render_footer()}\n"
        '<script src="site/menu.js" defer></script>\n'
        '<script src="site/site.js" defer></script>\n'
        "</body>\n"
        "</html>\n"
    )


def build_all_outputs() -> dict[pathlib.Path, str]:
    outputs: dict[pathlib.Path, str] = {}
    outputs[DOCS_DIR / "docs.html"] = render_docs_index()
    for group in GROUPS:
        entries = [e for e in PUBLIC_DOCS if e.group_id == group.group_id]
        for entry in entries:
            src_path = DOCS_DIR / entry.filename
            if not src_path.is_file():
                raise FileNotFoundError(f"Missing Markdown source: {src_path}")
            md_text = src_path.read_text(encoding="utf-8")
            outputs[DOCS_DIR / entry.html_name] = render_doc_page(entry, entries, md_text)
    return outputs


def run_self_test() -> int:
    # 1. Heading slugification (matches BUILD.md link in USAGE.md)
    seen: dict[str, int] = {}
    assert slugify_heading("启用真正的 VPN 隧道（阶段 2 工作）", seen) == "启用真正的-vpn-隧道阶段-2-工作"
    assert slugify_heading("Overview", seen) == "overview"
    assert slugify_heading("Overview", seen) == "overview-1"

    # 2. Link rewriting
    assert rewrite_link("proxied-latency.md", "why-qingzhou.md") == ("proxied-latency.html", False)
    assert rewrite_link("BUILD.md#启用真正的-vpn-隧道阶段-2-工作", "USAGE.md") == (
        "BUILD.html#启用真正的-vpn-隧道阶段-2-工作",
        False,
    )
    assert rewrite_link("../Apps/README.md", "BUILD.md") == (
        f"{GITHUB_BLOB_BASE}Apps/README.md",
        True,
    )
    assert rewrite_link("S2-TESTING.md", "USAGE.md") == (
        f"{GITHUB_BLOB_BASE}docs/S2-TESTING.md",
        True,
    )
    assert rewrite_link("fixtures/selection-scenarios.example.json", "SELECTION-REPLAY.md") == (
        f"{GITHUB_BLOB_BASE}docs/fixtures/selection-scenarios.example.json",
        True,
    )
    assert rewrite_link("index.html", "proxied-latency.md") == ("index.html", False)

    # 3. Markdown rendering: table, code copy, ASCII diagram without copy, inline, task item
    sample = (
        "---\ntitle: Sample\n---\n\n"
        "# Heading One\n\n"
        "## Section Alpha\n\n"
        "See [Build](BUILD.md#step-1) and [Apps](../Apps/README.md).\n\n"
        "| Col A | Col B |\n| --- | --- |\n| `a\\|b` | ok |\n\n"
        "```sh\necho hi\n```\n\n"
        "```\n┌───┐\n│ A │\n└───┘\n```\n\n"
        "- [x] done\n"
    )
    meta, rendered, toc = render_markdown(sample, "USAGE.md")
    assert meta["title"] == "Sample"
    assert toc == [(2, "section-alpha", "Section Alpha")]
    assert '<div class="table-scroll"><table>' in rendered
    assert "<code>a|b</code>" in rendered
    assert rendered.count('data-copy-target=') == 1, "ASCII box diagram should not include copy button"
    assert 'href="BUILD.html#step-1"' in rendered
    assert f'href="{GITHUB_BLOB_BASE}Apps/README.md"' in rendered
    assert 'type="checkbox" disabled checked' in rendered

    print("build-site.py self-test passed.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify generated HTML files match docs/*.md.")
    parser.add_argument("--self-test", action="store_true", help="Run internal unit tests.")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    outputs = build_all_outputs()
    if args.check:
        stale: list[str] = []
        for path, expected in sorted(outputs.items()):
            rel = str(path.relative_to(REPO_ROOT))
            if not path.is_file():
                stale.append(f"missing: {rel}")
            elif path.read_text(encoding="utf-8") != expected:
                stale.append(f"out-of-date: {rel}")
        if stale:
            print("Site build check failed:", file=sys.stderr)
            for item in stale:
                print(f"  - {item}", file=sys.stderr)
            print("Run `python3 scripts/build-site.py` to regenerate.", file=sys.stderr)
            return 1
        print(f"Site build check passed ({len(outputs)} generated HTML pages up to date).")
        return 0

    for path, content in sorted(outputs.items()):
        path.write_text(content, encoding="utf-8")
    print(f"Generated {len(outputs)} HTML pages in docs/.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
