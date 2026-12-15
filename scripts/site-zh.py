#!/usr/bin/env python3
"""Builds docs/zh/index.html, the Chinese page of the site, from docs/index.html.

The page carries both languages; this one opens in Chinese, with its own
title, description and structured data (docs/zh/head.html) for search
engines, and paths one folder up. Run `make site` after editing either.
"""
import re
from pathlib import Path

docs = Path(__file__).resolve().parent.parent / "docs"
page = (docs / "index.html").read_text()
head = (docs / "zh" / "head.html").read_text()
start, end = page.index("<title>"), page.index("<style>")
page = page[:start] + head + page[end:]
page = page.replace('<html lang="en">', '<html lang="zh-CN">', 1).replace('<body class="en">', '<body class="zh">', 1)
page = re.sub(r'(src|href)="(icon\.png|og\.png|demo\.png)"', r'\1="../\2"', page)
(docs / "zh" / "index.html").write_text(page)
print("wrote docs/zh/index.html")
