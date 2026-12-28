#!/usr/bin/env python3
"""Static guard for Qingzhou's zero-fluff UI copy policy and rulesync consistency."""

from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import argparse
from html.parser import HTMLParser
import json
import pathlib
import re
from typing import Iterable

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent

RULES: tuple[tuple[str, re.Pattern[str]], ...] = (
    (
        "rule1_layout_click_confession",
        re.compile(
            r"按.{0,8}聚合|依.{0,8}彙整|依.{0,8}聚合|\baggregated\s+by\b|\bgrouped\s+by\s+scenario\b"
            r"|按生活场景自动汇总|依生活場景自動彙總"
            r"|按连接次数排序|依連線次數排序|\bsorted\s+by\s+connection\s+count\b|接続回数順"
            r"|每维右侧是|每維右側是|\bto\s+the\s+right\s+of\s+each\s+dimension\b"
            r"|点击查看详情|點擊查看詳情|\b(?:click|tap)\s+to\s+view\s+details\b|(?:クリック|タップ)して詳細を表示"
            r"|点击修改|點擊修改|\b(?:click|tap)\s+to\s+edit\b"
            r"|点击任意节点|點擊任意節點|\b(?:click|tap)\s+any\s+node\s+to\s+trace\b"
            r"|点击立即重连|點擊立即重連|\b(?:click|tap)\s+reconnect\s+now\s+to\s+sync\b"
            r"|先点上面的|先點上面的|点「复制」后粘贴|點「複製」後貼上|请点「复制」后|請點「複製」後",
            re.IGNORECASE,
        ),
    ),
    (
        "rule2_default_compliance_boast",
        re.compile(
            r"默认关闭|預設關閉|默认开启|預設開啟|\b(?:off|on|disabled|enabled)\s+by\s+default\b"
            r"|デフォルトで(?:オフ|オン|無効|有効)|既定で(?:オフ|オン|無効|有効)"
            r"|默认参数已针对|預設參數已針對|\bdefault\s+parameters\s+are\s+optimized\b"
            r"|不跨应用跟踪|不跨应用追踪|不跨應用追蹤|不跨應用跟蹤|\bdoes\s+not\s+track\s+across\s+apps\b|\bno\s+cross-app\s+tracking\b|不收集\s*IDFA"
            r"|本地处理安全可靠|本機處理安全可靠|\bprocessed\s+locally\s+and\s+securely\b"
            r"|仅存本机，不参与云同步|僅存本機，不參與雲端同步|\bstored\s+locally\s+only,\s+never\s+synced\b"
            r"|零遥测|零遙測|\bzero\s+telemetry\b|零三方\s*SDK\s*承诺|零第三方\s*SDK\s*承諾|零数据收集|零資料收集|\bzero\s+data\s+collection\b"
            r"|不影响.{0,12}功能|不影響.{0,12}功能|不影响正常上网|不影響正常上網|不影响手动开启的\s*VPN|不影響手動開啟的\s*VPN|\bdoes\s+not\s+affect\s+manually\s+started\s+VPN\b",
            re.IGNORECASE,
        ),
    ),
    (
        "rule3_internal_jargon",
        re.compile(
            r"V4\s*投影|结构化维度|結構化維度|四层精简标准|四層精簡標準"
            r"|本机规则模拟|本機規則模擬|\blocal\s+rule\s+simulation\b|ローカルルールシミュレーション"
            r"|xray\s*TUN\s*隧道|xray-core\s+v\d|基于\s*Xray-core|基於\s*Xray-core|\bpowered\s+by\s+Xray-core(?!\s*\(MPL)|Xray-core\s*搭載|让\s*xray\s*携带|讓\s*xray\s*攜帶"
            r"|\bIPIfNonMatch\b|geosite\s*分类白名单|geosite\s*分類白名單"
            r"|内置\s*geosite/geoip|內建\s*geosite/geoip|\bbuilt-in\s+geosite/geoip\b|組み込み\s*geosite/geoip"
            r"|geosite:cn\s*已去重|\bdeduplicated\s+by\s+geosite:cn\b|geosite:cn\s*で重複除外"
            r"|按内存预算抽样|依記憶體預算抽樣|\bsampled\s+to\s+stay\s+within\s+the\s+memory\s+budget\b",
            re.IGNORECASE,
        ),
    ),
    (
        "rule4_tombstone_leak",
        re.compile(
            r"未实现|未實現|尚未实现|尚未實現|\bnot\s+yet\s+implemented\b|\bnot\s+implemented\b|未実装"
            r"|暂不支持|暫不支援|暫不支持|\bnot\s+supported\s+yet\b|\bcurrently\s+unsupported\b|現在未対応|現在は未対応"
            r"|暂未开放|暫未開放|尚未开放|尚未開放|敬请期待|敬請期待|后续支持|後續支援|\bcoming\s+soon\b|近日公開"
            r"|已按要求隐藏|已按要求隱藏|已按要求过滤|已按要求過濾|按要求隐藏|按要求隱藏|按要求去掉|已过滤|已過濾|\b(?:hidden|filtered)\s+as\s+requested\b"
            r"|不包含|不含此前|\bdoes\s+not\s+include\s+recent\b"
            r"|仅展示|僅展示|仅显示|僅顯示|已展示前|已顯示前|\bonly\s+showing\s+top\b|\bshowing\s+first\s+\d+\s+only\b|上位\s*\d+\s*件のみ表示"
            r"|仅支持|僅支援|僅支持|仅含|僅含|\bonly\s+Rule\s+mode\s+is\s+supported\b|ルールモードのみ対応"
            r"|从此版本开始|從此版本開始|安装此版本|安裝此版本|无法.{0,10}补回此前|無法.{0,10}補回此前"
            r"|（仅\s*macOS）|（僅\s*macOS）|\(macOS\s+only\)",
            re.IGNORECASE,
        ),
    ),
    (
        "rule5_redundant_fluff",
        re.compile(
            r"一页看懂|一頁看懂|\ball\s+on\s+one\s+page\b|1\s*ページで丸わかり|一目でわかります"
            r"|免解锁、免找图标|免解鎖、免找圖示|\bno\s+unlocking,\s+no\s+hunting\s+for\s+icons\b"
            r"|打开「[^」]+」看看|打開「[^」]+」看看"
            r"|Apple\s*不允许任何\s*App\s*替你|\bApple\s+does\s+not\s+allow\s+any\s+app\s+to\s+pre-install\b"
            r"|磁盘上还没有.{0,8}文件|磁碟上還沒有.{0,8}檔案",
            re.IGNORECASE,
        ),
    ),
)

FRONTMATTER_RE = re.compile(r"\A---\s*\n.*?\n---\s*\n", re.DOTALL)
REQUIRED_RULE_HEADING = "## 7. 产品界面零废话铁律"
REQUIRED_RULE_ITEMS = (
    "1. **禁写布局与交互方式的自白**",
    "2. **禁写默认状态与底层合规机制的自夸小字**",
    "3. **禁暴露内部研发/架构黑话**",
    "4. **禁将负面开发约束与功能缺席写进界面（防指令泄漏）**",
    "5. **删字检验**",
)
SCANNED_LOCS = ("zh-Hans", "zh-Hant", "en", "ja")
SKIP_XCSTRINGS = {"InfoPlist.xcstrings"}
SKIP_LOG_CALL_RE = re.compile(
    r"\b(?:logger|diag)\.(?:debug|info|notice|warn|warning|error|fault|critical|log)\s*\("
    r"|\bos_log\s*\(|\bos\.Logger\s*\("
)


class HTMLCopyExtractor(HTMLParser):
    """Extract visible text and user-facing attributes outside style/script/doc-markdown tags."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._skip_depth = 0
        self._skip_tag_stack: list[str] = []
        self.items: list[tuple[int, str]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        tag_lower = tag.lower()
        attr_map = {name.lower(): (value or "") for name, value in attrs}
        if self._skip_depth > 0:
            if tag_lower in ("style", "script") or tag_lower == self._skip_tag_stack[-1]:
                self._skip_depth += 1
                self._skip_tag_stack.append(tag_lower)
            return
        if tag_lower in ("style", "script") or attr_map.get("data-doc-markdown") == "true":
            self._skip_depth = 1
            self._skip_tag_stack.append(tag_lower)
            return
        line = self.getpos()[0]
        for name, value in attrs:
            if not value:
                continue
            attr_lower = name.lower()
            if attr_lower in ("data-zh", "data-en"):
                self.items.append((line, value))
            elif tag_lower == "meta" and attr_lower == "content":
                self.items.append((line, value))

    def handle_endtag(self, tag: str) -> None:
        tag_lower = tag.lower()
        if self._skip_depth > 0 and self._skip_tag_stack and tag_lower == self._skip_tag_stack[-1]:
            self._skip_tag_stack.pop()
            self._skip_depth -= 1

    def handle_data(self, data: str) -> None:
        if self._skip_depth > 0:
            return
        text = data.strip()
        if text:
            self.items.append((self.getpos()[0], text))


def check_text(source: str, location: str, text: str) -> list[str]:
    findings: list[str] = []
    for rule_name, pattern in RULES:
        match = pattern.search(text)
        if match:
            snippet = text.replace("\n", "\\n")
            if len(snippet) > 100:
                snippet = snippet[:97] + "..."
            findings.append(
                f"[{rule_name}] {source}:{location} matched {match.group(0)!r} in {snippet!r}"
            )
    return findings


def strip_frontmatter(markdown: str) -> str:
    return FRONTMATTER_RE.sub("", markdown, count=1)


def check_rulesync_consistency(root: pathlib.Path) -> list[str]:
    findings: list[str] = []
    source_path = root / ".rulesync/rules/overview.md"
    if not source_path.is_file():
        return ["[rulesync] Missing source file: .rulesync/rules/overview.md"]

    source_body = strip_frontmatter(source_path.read_text(encoding="utf-8")).strip()
    if REQUIRED_RULE_HEADING not in source_body:
        findings.append(
            f"[rulesync] .rulesync/rules/overview.md missing heading {REQUIRED_RULE_HEADING!r}"
        )
    for item in REQUIRED_RULE_ITEMS:
        if item not in source_body:
            findings.append(
                f"[rulesync] .rulesync/rules/overview.md missing required item {item!r}"
            )

    for rel in ("AGENTS.md", "CLAUDE.md"):
        target = root / rel
        if not target.is_file():
            findings.append(f"[rulesync] Missing generated file: {rel}")
            continue
        target_body = target.read_text(encoding="utf-8").strip()
        if target_body != source_body:
            findings.append(
                f"[rulesync] {rel} is out of sync with .rulesync/rules/overview.md; "
                "run `rulesync generate`"
            )
    return findings


def strip_comments_preserving_offsets(text: str) -> str:
    """Replace // and nested /* ... */ comments outside strings with spaces (keeping newlines)."""
    out: list[str] = []
    i = 0
    n = len(text)
    in_block = 0
    in_line_comment = False

    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue

        if in_block > 0:
            if ch == "/" and nxt == "*":
                in_block += 1
                out.append("  ")
                i += 2
            elif ch == "*" and nxt == "/":
                in_block -= 1
                out.append("  ")
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            out.append("  ")
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block = 1
            out.append("  ")
            i += 2
            continue
        if text.startswith('"""', i):
            out.append('"""')
            i += 3
            while i < n and not text.startswith('"""', i):
                c = text[i]
                if c == "\\" and i + 1 < n:
                    out.append(c)
                    out.append(text[i + 1])
                    i += 2
                    continue
                out.append(c)
                i += 1
            if text.startswith('"""', i):
                out.append('"""')
                i += 3
            continue
        if ch == '"':
            out.append('"')
            i += 1
            while i < n:
                c = text[i]
                if c == "\\" and i + 1 < n:
                    out.append(c)
                    out.append(text[i + 1])
                    i += 2
                    continue
                out.append(c)
                i += 1
                if c == '"' or c == "\n":
                    break
            continue

        out.append(ch)
        i += 1

    return "".join(out)


def find_log_call_spans(code: str) -> list[tuple[int, int]]:
    """Return balanced-parenthesis argument spans for logger/diag/os_log calls."""
    spans: list[tuple[int, int]] = []
    n = len(code)
    for match in SKIP_LOG_CALL_RE.finditer(code):
        open_idx = match.end() - 1
        depth = 0
        i = open_idx
        while i < n:
            if code.startswith('"""', i):
                i += 3
                while i < n and not code.startswith('"""', i):
                    i += 2 if code[i] == "\\" and i + 1 < n else 1
                if code.startswith('"""', i):
                    i += 3
                continue
            ch = code[i]
            if ch == '"':
                i += 1
                while i < n:
                    if code[i] == "\\" and i + 1 < n:
                        i += 2
                        continue
                    end_char = code[i]
                    i += 1
                    if end_char == '"' or end_char == "\n":
                        break
                continue
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    spans.append((open_idx, i + 1))
                    break
            i += 1
    return spans


def extract_swift_strings(text: str) -> list[tuple[int, int, str]]:
    """Extract single-line and multiline Swift string literals with (line, offset, content)."""
    code = strip_comments_preserving_offsets(text)
    literals: list[tuple[int, int, str]] = []
    i = 0
    n = len(code)
    line_no = 1

    while i < n:
        if code.startswith('"""', i):
            start_line = line_no
            start_offset = i
            i += 3
            buf: list[str] = []
            while i < n and not code.startswith('"""', i):
                c = code[i]
                if c == "\\" and i + 1 < n:
                    buf.append(c)
                    buf.append(code[i + 1])
                    if code[i + 1] == "\n":
                        line_no += 1
                    i += 2
                    continue
                if c == "\n":
                    line_no += 1
                buf.append(c)
                i += 1
            if code.startswith('"""', i):
                i += 3
            literals.append((start_line, start_offset, "".join(buf)))
            continue
        ch = code[i]
        if ch == '"':
            start_line = line_no
            start_offset = i
            i += 1
            buf = []
            while i < n:
                c = code[i]
                if c == "\\" and i + 1 < n:
                    buf.append(c)
                    buf.append(code[i + 1])
                    if code[i + 1] == "\n":
                        line_no += 1
                    i += 2
                    continue
                if c == '"':
                    i += 1
                    break
                if c == "\n":
                    line_no += 1
                    break
                buf.append(c)
                i += 1
            literals.append((start_line, start_offset, "".join(buf)))
            continue
        if ch == "\n":
            line_no += 1
        i += 1

    return literals


def offset_in_spans(offset: int, spans: list[tuple[int, int]]) -> bool:
    return any(start <= offset < end for start, end in spans)


def scan_swift_source(source: str, text: str) -> list[str]:
    """Scan a single Swift source string, skipping only literals inside log-call parens."""
    code = strip_comments_preserving_offsets(text)
    log_spans = find_log_call_spans(code)
    findings: list[str] = []
    for line_no, offset, content in extract_swift_strings(text):
        if offset_in_spans(offset, log_spans):
            continue
        findings.extend(check_text(source, str(line_no), content))
    return findings


def iter_swift_files(root: pathlib.Path) -> Iterable[pathlib.Path]:
    dirs = (
        root / "Sources/QingzhouApp",
        root / "Sources/QingzhouProtocols",
        root / "Sources/QingzhouSubscription",
        root / "Apps/App-Shared",
        root / "Apps/Widget-Shared",
        root / "Apps/Tunnel-Shared",
        root / "Apps/iOS",
        root / "Apps/macOS",
        root / "Apps/Filter-macOS",
    )
    seen: set[pathlib.Path] = set()
    for directory in dirs:
        if not directory.is_dir():
            continue
        for path in sorted(directory.rglob("*.swift")):
            if path not in seen:
                seen.add(path)
                yield path
    # Note: Sources/XrayConfig/RoutingRuleConverter.swift is intentionally excluded:
    # XrayRuleDiagnostic.message is an internal developer/unit-test diagnostic field;
    # RulesView.swift switches on diag.kind and renders localized UI copy instead.
    for rel in (
        "Sources/XrayConfig/NodeConverter.swift",
        "Sources/XrayConfig/SplitExitPlan.swift",
    ):
        path = root / rel
        if path.is_file() and path not in seen:
            seen.add(path)
            yield path


def scan_xcstrings(root: pathlib.Path) -> list[str]:
    findings: list[str] = []
    dirs = (
        root / "Apps/App-Shared",
        root / "Apps/Tunnel-Shared",
        root / "Apps/Widget-Shared",
    )
    for directory in dirs:
        if not directory.is_dir():
            continue
        for path in sorted(directory.glob("*.xcstrings")):
            if path.name in SKIP_XCSTRINGS:
                continue
            rel = str(path.relative_to(root))
            data = json.loads(path.read_text(encoding="utf-8"))
            for key, entry in data.get("strings", {}).items():
                findings.extend(check_text(rel, f"key:{key[:40]}", key))
                locs = entry.get("localizations") or {}
                for lang in SCANNED_LOCS:
                    loc = locs.get(lang) or {}
                    val = ((loc.get("stringUnit") or {}).get("value")) or ""
                    if val:
                        findings.extend(check_text(rel, f"{lang}:{key[:32]}", val))
    return findings


def scan_swift(root: pathlib.Path) -> list[str]:
    findings: list[str] = []
    for path in iter_swift_files(root):
        rel = str(path.relative_to(root))
        findings.extend(scan_swift_source(rel, path.read_text(encoding="utf-8")))
    return findings


def scan_docs(root: pathlib.Path) -> list[str]:
    findings: list[str] = []
    docs_dir = root / "docs"
    if docs_dir.is_dir():
        for html_path in sorted(docs_dir.glob("*.html")):
            rel = str(html_path.relative_to(root))
            parser = HTMLCopyExtractor()
            parser.feed(html_path.read_text(encoding="utf-8"))
            for line, text in parser.items:
                findings.extend(check_text(rel, str(line), text))

    cfg_path = root / "docs/_config.yml"
    if cfg_path.is_file():
        for idx, line in enumerate(cfg_path.read_text(encoding="utf-8").splitlines(), 1):
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            findings.extend(check_text("docs/_config.yml", str(idx), line))
    return findings


def run_self_test() -> int:
    must_match = (
        ("rule1_layout_click_confession", "点击任意节点追踪路径明细"),
        ("rule1_layout_click_confession", "按连接次数排序 · 12 个域名"),
        ("rule1_layout_click_confession", "历史按天聚合"),
        ("rule1_layout_click_confession", "Click to view details"),
        ("rule2_default_compliance_boast", "默认关闭，不跨应用跟踪"),
        ("rule2_default_compliance_boast", "預設關閉，不跨應用追蹤"),
        ("rule2_default_compliance_boast", "off by default"),
        ("rule2_default_compliance_boast", "デフォルトでオフです。"),
        ("rule2_default_compliance_boast", "默认参数已针对日常使用优化，普通用户通常无需修改。"),
        ("rule2_default_compliance_boast", "零遥测零收集"),
        ("rule2_default_compliance_boast", "Zero telemetry, zero data collection."),
        ("rule2_default_compliance_boast", "仅存本机，不参与云同步"),
        ("rule2_default_compliance_boast", "不影响手动开启的 VPN"),
        ("rule3_internal_jargon", "V4 投影"),
        ("rule3_internal_jargon", "本机规则模拟"),
        ("rule3_internal_jargon", "规则模式全局使用 IPIfNonMatch。"),
        ("rule3_internal_jargon", "不在内置 geosite 分类白名单里"),
        ("rule3_internal_jargon", "xray-core v26.6.27 未原生支持"),
        ("rule3_internal_jargon", "基于 Xray-core 的原生加密代理客户端"),
        ("rule3_internal_jargon", "国内名单尚未下载，当前只用内置 geosite/geoip"),
        ("rule3_internal_jargon", "geosite:cn 已去重"),
        ("rule3_internal_jargon", "按内存预算抽样过"),
        ("rule4_tombstone_leak", "功能暂未开放，敬请期待"),
        ("rule4_tombstone_leak", "暂不支持的协议：SSR"),
        ("rule4_tombstone_leak", "暫不支援的協定：SSR"),
        ("rule4_tombstone_leak", "已按要求隐藏"),
        ("rule4_tombstone_leak", "当前统计不包含最近流量"),
        ("rule4_tombstone_leak", "仅显示前 8"),
        ("rule4_tombstone_leak", "僅顯示前 8"),
        ("rule4_tombstone_leak", "仅含 cn / private"),
        ("rule4_tombstone_leak", "仅支持规则代理模式"),
        ("rule4_tombstone_leak", "Split-Exit is enabled; only Rule mode is supported."),
        ("rule4_tombstone_leak", "从此版本开始记录日度流量，无法从月度总量补回历史每日用量。"),
        ("rule4_tombstone_leak", "进程名（仅 macOS）"),
        ("rule5_redundant_fluff", "全部配方一页看懂。"),
        ("rule5_redundant_fluff", "磁盘上还没有任何文件。"),
        ("rule5_redundant_fluff", "打开「设置」看看"),
    )
    must_pass = (
        "忽略 IP：已隐藏 7 条纯 IP 连接",
        "暂不恢复",
        "直连网络暂不可用",
        "不支持 TUIC 协议",
        "Mac 已开启分流方案，代理模式已固定为规则",
        "分流方案已固定为规则模式",
        "还有 5 个域名",
        "筛选：代理连接",
        "大量连接为纯 IP",
        "开启 VPN 后开始记录本次会话的域名流量。",
        "内置域名库不含分类「foo」，该规则不会生效。",
        "受 iOS 系统限制，自动化需在「快捷指令」App 内手动创建一次。",
        "Powered by xray-core (MPL-2.0), libXray & Yams",
        "原生加密代理客户端",
        "Swift 6.0",
    )

    errors: list[str] = []
    for expected_rule, sample in must_match:
        hits = check_text("self-test", "must-match", sample)
        if not any(h.startswith(f"[{expected_rule}]") for h in hits):
            errors.append(f"Expected {expected_rule} to match {sample!r}, got {hits}")

    for sample in must_pass:
        hits = check_text("self-test", "must-pass", sample)
        if hits:
            errors.append(f"Expected zero false positives for {sample!r}, got {hits}")

    # Swift parser unit checks: multiline strings and balanced log-call skipping
    multiline_hits = scan_swift_source(
        "self-test.swift",
        'let x = """\n点击查看详情\n"""\n',
    )
    if not any("rule1_layout_click_confession" in h for h in multiline_hits):
        errors.append(f"Expected multiline Swift string to be caught, got {multiline_hits}")

    diag_ui_hits = scan_swift_source(
        "self-test.swift",
        'Text(diag.message + "默认关闭")\n',
    )
    if not any("rule2_default_compliance_boast" in h for h in diag_ui_hits):
        errors.append(f"Expected Text(diag.message + ...) to be caught, got {diag_ui_hits}")

    diag_after_log_hits = scan_swift_source(
        "self-test.swift",
        'diag.info("默认关闭"); let y = Text("默认关闭")\n',
    )
    if len(diag_after_log_hits) != 1:
        errors.append(
            f"Expected exactly 1 hit after diag.info(...) call, got {diag_after_log_hits}"
        )

    log_only_hits = scan_swift_source(
        "self-test.swift",
        'logger.info("暂不支持 old_proto", category: "app")\n'
        'diag.info("默认关闭")\n'
        'os_log("默认关闭")\n',
    )
    if log_only_hits:
        errors.append(f"Expected log-call literals to be ignored, got {log_only_hits}")

    # HTML extractor checks: site chrome is scanned while data-doc-markdown="true" is skipped
    extractor = HTMLCopyExtractor()
    extractor.feed(
        '<header><span>点击查看详情</span></header>'
        '<article data-doc-markdown="true"><p>默认开启</p><article><p>未实现</p></article></article>'
        '<footer><span>零遥测</span></footer>'
    )
    html_hits: list[str] = []
    for line, text in extractor.items:
        html_hits.extend(check_text("self-test.html", str(line), text))
    if len(html_hits) != 2:
        errors.append(
            f"Expected HTMLCopyExtractor to catch exactly 2 chrome hits and skip doc-markdown, got {html_hits}"
        )

    if errors:
        for err in errors:
            print(err, file=sys.stderr)
        return 1
    print(
        f"UI copy guard self-test passed "
        f"({len(must_match)} positive, {len(must_pass)} negative, 4 Swift parser cases, 1 HTML doc-skip case)."
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Verify detection rules, Swift parser, and zero-false-positive samples.",
    )
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    findings: list[str] = []
    findings.extend(check_rulesync_consistency(REPO_ROOT))
    findings.extend(scan_xcstrings(REPO_ROOT))
    findings.extend(scan_swift(REPO_ROOT))
    findings.extend(scan_docs(REPO_ROOT))

    if findings:
        print(f"UI copy guard failed with {len(findings)} finding(s):", file=sys.stderr)
        for finding in findings:
            print(f"  - {finding}", file=sys.stderr)
        return 1

    print("UI copy guard passed (rulesync synced, 0 UI copy violations).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
