#!/usr/bin/env python3
"""Build the site's changelog page from release-notes/*.md.

    scripts/make-changelog.py [--out docs/changelog/index.html]

Every release-notes/vX.Y.Z.md becomes one entry, newest first. The date of
an entry is the date of its git tag; a version without a tag yet (notes
written before tagging) is left out. The sitemap's changelog entry gets the
newest release date. publish-release.sh runs this for every release.

The notes use a small Markdown subset: "### Section", "- bullet",
**bold**, `code` and [text](url).
"""
import argparse
import datetime
import html
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SITE = "https://xylem.t1nkl.dev"
REPO = "https://github.com/t1nkl/xylem"


def version_key(name):
    return tuple(int(part) for part in name.lstrip("v").split("."))


def tag_dates():
    out = subprocess.run(
        ["git", "-C", str(ROOT), "for-each-ref", "refs/tags",
         "--format=%(refname:short) %(creatordate:short)"],
        check=True, capture_output=True, text=True).stdout
    return dict(line.split() for line in out.splitlines() if line.strip())


def inline(text):
    # Code spans are taken out first, so ** or [x](y) inside them stay text.
    codes = []

    def keep(m):
        codes.append(m.group(1))
        return f"\0{len(codes) - 1}\0"

    text = re.sub(r"`([^`]+)`", keep, text)
    text = html.escape(text, quote=False)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    # The URL is escaped already; only a quote could still end the attribute.
    text = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)",
                  lambda m: f'<a href="{m.group(2).replace(chr(34), "&quot;")}">{m.group(1)}</a>', text)
    return re.sub(r"\0(\d+)\0",
                  lambda m: f"<code>{html.escape(codes[int(m.group(1))], quote=False)}</code>", text)


def sections(markdown):
    """[(title, [bullet html])] in the order the notes have them."""
    result = []
    for line in markdown.splitlines():
        line = line.rstrip()
        if line.startswith("### "):
            result.append((line[4:].strip(), []))
        elif line.startswith("- "):
            if not result:
                result.append(("Changes", []))
            result[-1][1].append(inline(line[2:].strip()))
        elif line.strip() and result and result[-1][1]:
            # A wrapped bullet continues the previous one.
            result[-1][1][-1] += " " + inline(line.strip())
        elif line.strip():
            sys.exit(f"unsupported line in release notes: {line!r}")
    return result


KINDS = {"New": "new", "Improved": "improved", "Fixed": "fixed", "Changed": "changed"}


def entry(version, date, notes, latest):
    plain = version.lstrip("v")
    day = datetime.date.fromisoformat(date)
    shown = f"{day:%B} {day.day}, {day.year}"
    badge = '<span class="latest">Latest</span>' if latest else ""
    parts = [f'<article class="rel" id="{version}">',
             '  <div class="meta">',
             f'    <h2><a href="#{version}">{plain}</a>{badge}</h2>',
             f'    <time datetime="{date}">{shown}</time>',
             f'    <a class="gh-rel" href="{REPO}/releases/tag/{version}">On GitHub</a>',
             '  </div>',
             '  <div class="notes">']
    for title, bullets in sections(notes):
        kind = KINDS.get(title, "changed")
        parts.append(f'    <h3 class="{kind}">{html.escape(title)}</h3>')
        parts.append("    <ul>")
        parts.extend(f"      <li>{b}</li>" for b in bullets)
        parts.append("    </ul>")
    parts += ["  </div>", "</article>"]
    return "\n".join(parts)


PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Changelog - Xylem</title>
<meta name="description" content="Every Xylem release and what changed in it: new features, improvements and fixes of the native Mac app for Claude Code.">
<meta name="robots" content="index, follow">
<meta name="author" content="t1nkl">
<link rel="canonical" href="{site}/changelog/">
<meta name="theme-color" content="#141414">
<meta name="color-scheme" content="dark">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Xylem">
<meta property="og:url" content="{site}/changelog/">
<meta property="og:title" content="Xylem changelog">
<meta property="og:description" content="Every Xylem release and what changed in it.">
<meta property="og:image" content="{site}/assets/og-image.png">
<meta name="twitter:card" content="summary_large_image">
<link rel="alternate" type="application/rss+xml" title="Xylem releases" href="{site}/appcast.xml">
<link rel="icon" type="image/png" sizes="32x32" href="../assets/favicon-32.png">
<link rel="icon" type="image/png" sizes="16x16" href="../assets/favicon-16.png">
<link rel="apple-touch-icon" sizes="180x180" href="../assets/apple-touch-icon.png">
<link rel="manifest" href="../site.webmanifest">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Schibsted+Grotesk:wght@400;500;700;800;900&family=Geist+Mono:wght@400;500&display=swap" rel="stylesheet">
<style>
  :root {{
    --page: #141414; --surface: #1A1A1A; --line: #2E2E2E;
    --text: #EBEBEB; --text2: #A0A0A0; --muted: #6B6B6B;
    --accent: #16A34A; --accent-press: #108E3F; --green: #49DE80;
    --blue: #6EA8FE; --amber: #F5A524;
    --body: "Schibsted Grotesk", ui-sans-serif, system-ui, -apple-system, sans-serif;
    --mono: "Geist Mono", ui-monospace, SFMono-Regular, Menlo, monospace;
  }}
  * {{ box-sizing: border-box; }}
  html {{ -webkit-text-size-adjust: 100%; scroll-padding-top: 80px; }}
  body {{ margin: 0; background: var(--page); color: var(--text); font: 18px/1.55 var(--body); -webkit-font-smoothing: antialiased; }}
  a {{ color: inherit; }}
  :focus-visible {{ outline: 2px solid var(--green); outline-offset: 3px; border-radius: 6px; }}
  .wrap {{ max-width: 1120px; margin: 0 auto; padding: 0 24px; }}
  code {{ font: 0.86em var(--mono); background: #262626; border-radius: 4px; padding: 1px 5px; color: #DADADA; }}

  .hdr {{ position: sticky; top: 0; z-index: 50; background: rgba(20,20,20,.82); -webkit-backdrop-filter: saturate(1.4) blur(14px); backdrop-filter: saturate(1.4) blur(14px); border-bottom: 1px solid var(--line); }}
  .top {{ display: flex; align-items: center; justify-content: space-between; padding: 14px 0; }}
  .brand {{ display: flex; align-items: center; gap: 10px; text-decoration: none; font: 700 20px/1 var(--body); }}
  .topr {{ display: flex; align-items: center; gap: 22px; }}
  .top nav {{ display: flex; gap: 22px; font-size: 15px; color: var(--text2); }}
  .top nav a {{ text-decoration: none; }}
  .top nav a:hover, .gh:hover {{ color: var(--text); }}
  .top nav a[aria-current] {{ color: var(--text); }}
  .gh {{ display: inline-flex; align-items: center; gap: 7px; font-size: 15px; color: var(--text2); text-decoration: none; }}
  .btn {{ display: inline-flex; align-items: center; gap: 7px; background: var(--accent); color: #fff; text-decoration: none; font: 700 14px/1 var(--body); padding: 8px 13px; border-radius: 9px; }}
  .btn:hover {{ background: var(--accent-press); }}
  @media (max-width: 680px) {{ .top nav {{ display: none; }} .topr {{ gap: 16px; }} }}

  .intro {{ padding: 72px 0 20px; }}
  h1 {{ font: 900 clamp(40px, 5.4vw, 64px)/1 var(--body); letter-spacing: -0.04em; margin: 0; }}
  .intro p {{ color: var(--text2); max-width: 36em; margin: 16px 0 0; }}

  .rel {{ display: grid; grid-template-columns: 200px minmax(0, 1fr); gap: 32px; padding: 40px 0; border-top: 1px solid var(--line); }}
  .rel:first-of-type {{ margin-top: 28px; }}
  .meta {{ align-self: start; position: sticky; top: 92px; display: flex; flex-direction: column; gap: 4px; }}
  .meta h2 {{ display: flex; align-items: center; gap: 10px; margin: 0; font: 800 30px/1.1 var(--body); letter-spacing: -0.03em; }}
  .meta h2 a {{ text-decoration: none; }}
  .meta h2 a:hover {{ color: var(--green); }}
  .latest {{ font: 700 12px/1 var(--body); letter-spacing: 0; color: #fff; background: var(--accent); padding: 5px 8px; border-radius: 999px; }}
  .meta time {{ color: var(--text2); font-size: 15px; }}
  .gh-rel {{ color: var(--muted); font-size: 14px; text-decoration: none; }}
  .gh-rel:hover {{ color: var(--text); text-decoration: underline; }}
  .notes h3 {{ display: inline-block; margin: 0 0 12px; font: 700 13px/1 var(--body); letter-spacing: .04em; text-transform: uppercase; padding: 6px 9px; border-radius: 7px; }}
  .notes ul + h3 {{ margin-top: 26px; }}
  .notes h3.new {{ color: var(--green); background: rgba(73,222,128,.1); }}
  .notes h3.improved {{ color: var(--blue); background: rgba(110,168,254,.1); }}
  .notes h3.fixed {{ color: var(--amber); background: rgba(245,165,36,.1); }}
  .notes h3.changed {{ color: var(--text2); background: rgba(255,255,255,.06); }}
  .notes ul {{ margin: 0; padding-left: 20px; color: var(--text2); font-size: 17px; }}
  .notes li {{ margin: 0 0 10px; padding-left: 4px; }}
  .notes li::marker {{ color: var(--muted); }}
  .notes strong {{ color: var(--text); font-weight: 700; }}
  .notes a {{ color: var(--text); }}
  @media (max-width: 760px) {{
    .rel {{ grid-template-columns: 1fr; gap: 16px; padding: 32px 0; }}
    .meta {{ position: static; flex-direction: row; flex-wrap: wrap; align-items: baseline; gap: 6px 14px; }}
    .meta h2 {{ font-size: 26px; }}
  }}

  footer {{ margin-top: 64px; padding: 32px 0 44px; border-top: 1px solid var(--line); color: var(--muted); font-size: 14px; }}
  footer .wrap {{ display: flex; flex-wrap: wrap; gap: 10px 32px; justify-content: space-between; }}
  footer p {{ margin: 0; }}
</style>
<script data-goatcounter="https://xylem.goatcounter.com/count" async src="https://gc.zgo.at/count.js"></script>
</head>
<body>
<div class="hdr">
<header class="wrap top">
  <a class="brand" href="../" aria-label="Xylem home">
    <img src="../assets/icon-192.png" width="28" height="28" alt="">
    Xylem
  </a>
  <div class="topr">
    <nav aria-label="Site"><a href="../#features">Features</a><a href="../#install">Install</a><a href="../#faq">Questions</a><a href="./" aria-current="page">Changelog</a></nav>
    <a class="gh" href="{repo}" data-goatcounter-click="github-changelog" data-goatcounter-title="GitHub (changelog)"><svg width="17" height="17" viewBox="0 0 16 16" aria-hidden="true" fill="currentColor"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg>GitHub</a>
    <a class="btn" href="{repo}/releases/latest" data-goatcounter-click="download-changelog" data-goatcounter-title="Download for Mac (changelog)"><svg width="15" height="15" viewBox="0 0 18 18" aria-hidden="true"><path d="M9 2v9m0 0 3.5-3.5M9 11 5.5 7.5M3 14.5h12" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>Download</a>
  </div>
</header>
</div>

<main class="wrap">
  <div class="intro">
    <h1>Changelog</h1>
    <p>What changed in every release of Xylem. The app updates itself: it downloads a new version in the background and installs it when you quit, then shows what's new.</p>
  </div>
{entries}
</main>

<footer>
  <div class="wrap">
    <p>Xylem is an independent project and is not affiliated with Anthropic. Claude is a trademark of Anthropic.</p>
    <p>This site counts visits with GoatCounter, without cookies or anything that identifies you.</p>
    <p>© 2026 t1nkl. Free and open source under the GNU GPL v3, <a href="{repo}">source code on GitHub</a>.</p>
  </div>
</footer>
</body>
</html>
"""


def update_sitemap(path, newest):
    text = path.read_text(encoding="utf-8")
    line = f"  <url><loc>{SITE}/changelog/</loc><lastmod>{newest}</lastmod></url>\n"
    pattern = re.compile(r"  <url><loc>" + re.escape(SITE) + r"/changelog/</loc>.*?</url>\n")
    if pattern.search(text):
        text = pattern.sub(line, text)
    else:
        text = text.replace("</urlset>", line + "</urlset>")
    path.write_text(text, encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--out", default=str(ROOT / "docs/changelog/index.html"))
    parser.add_argument("--sitemap", default=None,
                        help="sitemap.xml to update (default: the one next to the output's folder)")
    args = parser.parse_args()

    dates = tag_dates()
    notes = sorted((p for p in (ROOT / "release-notes").glob("v*.md")
                    if re.fullmatch(r"v\d+\.\d+\.\d+", p.stem)),
                   key=lambda p: version_key(p.stem), reverse=True)
    released = [p for p in notes if p.stem in dates]
    if not released:
        sys.exit("no tagged release has notes")
    entries = "\n".join(
        entry(p.stem, dates[p.stem], p.read_text(encoding="utf-8"), i == 0)
        for i, p in enumerate(released))

    out = pathlib.Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(PAGE.format(site=SITE, repo=REPO, entries=entries), encoding="utf-8")
    sitemap = pathlib.Path(args.sitemap) if args.sitemap else out.parent.parent / "sitemap.xml"
    if sitemap.exists():
        update_sitemap(sitemap, dates[released[0].stem])
    print(f"{out}: {len(released)} releases, newest {released[0].stem}")


if __name__ == "__main__":
    main()
