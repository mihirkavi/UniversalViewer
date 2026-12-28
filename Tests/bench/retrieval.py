# /// script
# requires-python = ">=3.11"
# dependencies = ["openpyxl==3.1.5", "xlsxwriter", "python-calamine", "python-docx", "python-pptx", "pymupdf", "pypdf", "pypdfium2", "markitdown[xlsx,docx,pptx,pdf]"]
# ///
"""Is uview really faster for agents, and are its answers right?

    uv run Tests/bench/retrieval.py [--json OUT] [--seed N]

Rules, so that the result can be trusted:
- Whole numbers stay below 2^53, because Excel files store numbers that way and would lose digits themselves.
- Files are new and random on every run. They are written by other people's libraries, never by ours.
- "First read" uses a file the server has never seen. Repeat reads, which come from its cache, are a separate row.
- Every timed answer is checked against what was written. One wrong answer and the row says WRONG.
- Python libraries run already loaded, inside this process: their best case. uview pays for its pipe and JSON.
- markitdown is left out for PDF, where one 40-page file took it 1.6 seconds.
- Command-line tools pay for starting a process, so uview's own one-off command is listed beside its server.
- Tool order is shuffled for every file. Rows where uview loses are printed like the others.
Not controlled: macOS keeps recently written files in memory, for every tool alike.
"""
import argparse, json, os, random, re, shutil, statistics, string, subprocess, sys, tempfile, time
from pathlib import Path

ap = argparse.ArgumentParser()
ap.add_argument("--json"); ap.add_argument("--seed", type=int, default=random.SystemRandom().randrange(10**9)); ap.add_argument("--uview")
args = ap.parse_args()
rng = random.Random(args.seed)
repo = Path(__file__).resolve().parents[2]
UVIEW = args.uview or subprocess.check_output(["swift", "build", "-c", "release", "--show-bin-path"], text=True, cwd=repo).strip() + "/uview"
word = lambda n=8: "".join(rng.choices(string.ascii_lowercase, k=n))
now = time.perf_counter


class Server:
    def __init__(self):
        self.p = subprocess.Popen([UVIEW, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8", bufsize=1); self.n = 0
        self.rpc("initialize", protocolVersion="2025-06-18")
    def rpc(self, method, **params):
        self.n += 1
        self.p.stdin.write(json.dumps(dict(jsonrpc="2.0", id=self.n, method=method, params=params)) + "\n"); self.p.stdin.flush()
        r = json.loads(self.p.stdout.readline()); assert r["id"] == self.n and "result" in r, r
        return r["result"]
    def call(self, tool, **a):
        r = self.rpc("tools/call", name=tool, arguments=a); assert not r["isError"], r
        return r["content"][0]["text"]
    def read(self, path, **a):
        """The whole file, following next_offset the way an agent has to."""
        out, offset = [], 0
        while True:
            head, _, body = self.call("read_file", path=str(path), offset=offset, **a).partition("\n\n")
            out.append(body); m = re.search(r"next_offset (\d+)", head.split("\n")[0])
            if not m: return "".join(out)
            offset = int(m[1])
    def memory(self): return int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(self.p.pid)])) // 1024
    def stop(self): self.p.stdin.close(); self.p.wait(5)


def run(*a): return subprocess.run([str(x) for x in a], capture_output=True, text=True, errors="replace").stdout
def value(cell):
    """The same value written differently is still right: 5.50 is 5.5, and 2026-01-02T00:00:00 is 2026-01-02."""
    cell = re.sub(r"^(-?\d+)\.0+$", r"\1", cell.strip())
    if re.fullmatch(r"-?\d+", cell): return cell  # as text, because a float would hide a wrong last digit
    try: return float(cell)
    except ValueError: return re.sub(r" 00:00:00$", "", re.sub(r"^(\d{4}-\d\d-\d\d)T", r"\1 ", cell.strip()))
def same_table(text, rows):
    """Every row and every cell, in place, and nothing more."""
    lines = [l for l in text.split("\n") if l.strip() and not re.match(r"--- .* ---$|## ", l)]
    if lines and lines[0].startswith("|"): cells = [l.strip().strip("|").split("|") for l in lines if not re.match(r"[|\s:-]+$", l)]
    else: cells = [l.split("\t" if "\t" in l else ",") for l in lines]
    return [[value(c) for c in r] for r in cells] == [[value(str(c)) for c in r] for r in rows]
def same_lines(text, wanted):
    """Every line in order, and nothing more except page, slide and sheet labels."""
    return [l.strip() for l in re.sub(r"(?m)^# ", "", text).replace("\r", "\n").split("\n") if l.strip() and not re.match(r"\s*(--- .* ---$|<!-- .* -->$)", l)] == wanted

# The checks themselves must be able to fail.
sample = [[word(), rng.randrange(999), 0.5 + i] for i in range(50)]; tsv = lambda rows: "\n".join("\t".join(map(str, r)) for r in rows)
assert same_table(tsv(sample), sample)
for broken in (sample[:-1], sample + sample[:1], sample[::-1], [r + ["x"] for r in sample], [[r[1], r[0], r[2]] for r in sample], sample[:9] + [[sample[9][0], sample[9][1], 1e9]] + sample[10:], [r[:2] for r in sample]): assert not same_table(tsv(broken), sample)
assert not same_table(tsv(sample).replace("\n", "\t"), sample) and not same_table("", sample)
lines = [f"{word()} {word()}" for _ in range(50)]; assert same_lines("\n".join(lines), lines)
for broken in (lines[1:], lines + ["x"], lines[::-1], [" ".join(lines)], []): assert not same_lines("\n".join(broken), lines)

results = []
def compare(title, samples, tools, check):
    """samples: one input per round. tools: name -> function(sample) -> answer. check(answer, sample) -> bool."""
    times, wrong, sizes = {n: [] for n in tools}, {n: 0 for n in tools}, {}
    for s in samples:
        for name in rng.sample(list(tools), len(tools)):
            t = now()
            try: answer = tools[name](s)
            except Exception as e: answer = None; print(f"  {name}: {type(e).__name__}: {str(e)[:120]}", file=sys.stderr)
            times[name].append((now() - t) * 1000)
            if answer is None or not check(answer, s): wrong[name] += 1
            sizes[name] = len(answer) if isinstance(answer, str) else 0
    print(f"\n{title}  ({len(samples)} rounds)")
    for name in sorted(tools, key=lambda n: statistics.median(times[n])):
        t = sorted(times[name]); row = dict(test=title, tool=name, median_ms=round(statistics.median(t), 2), worst_ms=round(t[-1], 2), rounds=len(t), wrong=wrong[name], chars=sizes[name])
        results.append(row)
        print(f"  {name:34}{row['median_ms']:>10.2f} ms   worst {row['worst_ms']:>9.2f}   {'WRONG %d of %d' % (wrong[name], len(t)) if wrong[name] else 'right'}")


def make_files(d, rounds=9):
    import docx, openpyxl, pptx, pymupdf, xlsxwriter
    from datetime import datetime, timedelta
    kinds = {k: [] for k in ["words", "dates", "docx", "pptx", "pdf", "csv", "txt"]}
    head = ["Name", "Count", "Size", "Place", "Code", "A", "B", "C"]
    for i in range(rounds):
        rows = [head] + [[word(), rng.randrange(10**6), rng.randrange(1000) + 0.125 * rng.randrange(1, 8), word(12), rng.randrange(10**9)] + [word(5) for _ in range(3)] for _ in range(3000)]
        p = d / f"{word()}.xlsx"; wb = openpyxl.Workbook(); [wb.active.append(r) for r in rows]; wb.save(p); kinds["words"].append((p, rows))
        p = d / f"{word()}.csv"; p.write_text("".join(",".join(map(str, r)) + "\n" for r in rows)); kinds["csv"].append((p, rows))
        rows = [head] + [[word(), datetime(2020, 1, 1) + timedelta(days=rng.randrange(3000)), float("%.16G" % rng.random()), datetime(2020, 1, 1) + timedelta(seconds=rng.randrange(10**8)), rng.randrange(1, 999) / 1000]
                         + [float("%.16G" % (rng.random() * 1000)), rng.randrange(10**15, 2**53), word()] for _ in range(3000)]
        p = d / f"{word()}.xlsx"; wb = xlsxwriter.Workbook(str(p)); ws = wb.add_worksheet(); looks = [None, "yyyy-mm-dd", None, "yyyy-mm-dd hh:mm:ss", "0.0%", "0.00", "0", None]
        looks = [wb.add_format({"num_format": f} if f else {}) for f in looks]
        for r, row in enumerate(rows):
            for c, v in enumerate(row): (ws.write_datetime if isinstance(v, datetime) else ws.write)(r, c, v, looks[c])
        wb.close(); kinds["dates"].append((p, rows))
        lines = [" ".join(word(rng.randrange(3, 10)) for _ in range(12)) for _ in range(600)]
        p = d / f"{word()}.docx"; x = docx.Document(); [x.add_paragraph(l) for l in lines]; x.save(p); kinds["docx"].append((p, lines))
        p = d / f"{word()}.txt"; p.write_text("\n".join(lines * 5)); kinds["txt"].append((p, lines * 5))
        p = d / f"{word()}.pptx"; x = pptx.Presentation(); facts = []
        for n in range(30):
            s = x.slides.add_slide(x.slide_layouts[1]); a, b = word(12), " ".join(word() for _ in range(20)); s.shapes.title.text = a; s.placeholders[1].text = b; facts += [a, b]
        x.save(p); kinds["pptx"].append((p, facts))
        p = d / f"{word()}.pdf"; x = pymupdf.open(); facts = []
        for n in range(40):
            page = x.new_page(); ls = [" ".join(word(6) for _ in range(9)) for _ in range(40)]; page.insert_text((50, 60), ls, fontsize=10); facts += ls
        x.save(p); kinds["pdf"].append((p, facts))
    return kinds


def make_tree(d, folders=6000, files=10):
    truth = {}
    parents = [d]
    for i in range(folders):
        f = rng.choice(parents[-400:]) / f"{word(6)}{i}"; f.mkdir(); parents.append(f)
        if len(f.parts) - len(d.parts) > 8: parents.pop()
        for j in range(files):
            p = f / f"{word(7)} {word(5)}.{rng.choice(['txt', 'pdf', 'md', 'swift', 'png'])}"; os.close(os.open(p, os.O_CREAT)); truth[str(p)] = p.name
    return truth


tmp = Path(tempfile.mkdtemp(prefix="uview-bench-")).resolve()
try:
    print(f"seed {args.seed} · {subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip()} · macOS {run('sw_vers', '-productVersion').strip()}")
    t = now(); server = Server(); server.call("find_files", query="zzqqxx"); print(f"server start, including reading the names in your home folder: {(now() - t) * 1000:.0f} ms")

    # ---- Finding by name
    (tmp / "tree").mkdir(); truth = make_tree(tmp / "tree"); root = str(tmp / "tree")
    t = now(); server.call("find_files", query="zzqqxx", folder=root); first = (now() - t) * 1000
    print(f"tree of {len(truth):,} files in 6,000 folders; first search there, reading every folder: {first:.0f} ms")
    results.append(dict(test="First search in a new folder", tool="uview server", median_ms=round(first, 1), rounds=1, wrong=0))
    paths = lambda text: {os.path.realpath(l.split("\t")[0]) for l in text.split("\n") if l.startswith("/")}
    def wanted(words): return {p for p, n in truth.items() if all(w in n for w in words)}
    def just_started(q):
        fresh = Server()
        try: return fresh.call("find_files", query=" ".join(q), folder=root, limit=200)
        finally: fresh.p.kill()
    names = rng.sample(list(truth.values()), 25)
    finders = {
        "uview server, names in memory": lambda q: server.call("find_files", query=" ".join(q), folder=root, limit=200),
        "uview server, just started": just_started,
        "uview one-off command": lambda q: run(UVIEW, "find", " ".join(q), "--in", root),
        "fd": lambda q: run("fd", "-a", "-F", "-t", "f", q[0], *[x for w in q[1:] for x in ("--and", w)], root),
        "find": lambda q: run("find", root, "-type", "f", *[x for w in q for x in ("-name", f"*{w}*")]),
    }
    if not shutil.which("fd"): del finders["fd"]
    compare("Find a file by two words of its name", [n.rsplit(".", 1)[0].split(" ") for n in names], finders, lambda a, q: paths(a) == wanted(q))
    # A cached index is only honest if it can't be stale.
    stale = 0
    for i in range(20):
        f = Path(rng.choice(list(truth))).parent / f"fresh{word(9)}.txt"; f.write_text("a")
        stale += f.name not in server.call("find_files", query=f.stem, folder=root)
        f.write_text("a" * 1234); stale += "1234 bytes" not in server.call("find_files", query=f.stem, folder=root)
        f.unlink(); stale += f.name in server.call("find_files", query=f.stem, folder=root)
    print(f"\nStale answers after creating, changing and deleting a file: {stale} of 60"); results.append(dict(test="Stale answers", tool="uview server", wrong=stale, rounds=60))

    # ---- Reading
    import docx, openpyxl, pptx, pymupdf, pypdf, pypdfium2
    from markitdown import MarkItDown
    from python_calamine import CalamineWorkbook
    kinds = make_files(tmp); md = MarkItDown()
    def by_openpyxl(s):
        wb = openpyxl.load_workbook(s[0], read_only=True); return "\n".join("\t".join(map(str, r)) for ws in wb for r in ws.iter_rows(values_only=True))
    def by_calamine(s):
        book = CalamineWorkbook.from_path(str(s[0]))
        return "\n".join("\t".join(map(str, r)) for n in book.sheet_names for r in book.get_sheet_by_name(n).to_python())
    ours = {"uview server": lambda s: server.read(s[0]), "uview one-off command": None}
    def one_off(s):
        out, offset = [], 0
        while True:
            r = subprocess.run([UVIEW, "read", str(s[0]), "--offset", str(offset)], capture_output=True, text=True); out.append(r.stdout)
            m = re.search(r"--offset (\d+)", r.stderr)
            if not m: return "".join(out)
            offset = int(m[1])
    ours["uview one-off command"] = one_off
    markit = {"markitdown (loaded)": lambda s: md.convert(str(s[0])).text_content}
    others = {
        "words": {"openpyxl (loaded)": by_openpyxl, "calamine, Rust (loaded)": by_calamine, **markit},
        "dates": {"openpyxl (loaded)": by_openpyxl, "calamine, Rust (loaded)": by_calamine, **markit},
        "docx": {"python-docx (loaded)": lambda s: "\n".join(p.text for p in docx.Document(s[0]).paragraphs), "textutil (macOS)": lambda s: run("textutil", "-convert", "txt", "-stdout", s[0]), **markit},
        "pptx": {"python-pptx (loaded)": lambda s: "\n".join(h.text_frame.text for l in pptx.Presentation(s[0]).slides for h in l.shapes if h.has_text_frame), **markit},
        "pdf": {"pypdfium2, C++ (loaded)": lambda s: "\n".join(p.get_textpage().get_text_range() for p in pypdfium2.PdfDocument(s[0])), "pymupdf, C (loaded)": lambda s: "\n".join(p.get_text() for p in pymupdf.open(s[0])), "pypdf (loaded)": lambda s: "\n".join(p.extract_text() for p in pypdf.PdfReader(s[0]).pages)},
        "csv": {"Python open() (floor)": lambda s: s[0].read_text(), "cat": lambda s: run("cat", s[0])},
        "txt": {"Python open() (floor)": lambda s: s[0].read_text(), "cat": lambda s: run("cat", s[0])},
    }
    label = dict(words="Excel, 3,000 rows: words and short numbers", dates="Excel, 3,000 rows: dates, percentages, long numbers", docx="Word, 600 paragraphs", pptx="PowerPoint, 30 slides", pdf="PDF, 40 pages (uview uses 4 threads, the rest 1)", csv="CSV, 3,000 rows", txt="Plain text, 3,000 lines")
    right = lambda a, s: (same_table if isinstance(s[1][0], list) else same_lines)(a, s[1])
    for kind, samples in kinds.items(): compare(f"First read: {label[kind]}", samples, ours | others[kind], right)
    for kind in ["dates", "docx", "pdf"]: compare(f"Repeat read: {label[kind]}", kinds[kind][-1:] * 16, {"uview server": ours["uview server"]}, right)
    big = tmp / "big.bin"
    with open(big, "wb") as f: f.truncate(10 * 2**30); f.seek(9 * 2**30); f.write(b"needle here")
    compare("Read at 9 GB into a 10 GB file", [0] * 9, {"uview server": lambda _: server.call("read_file", path=str(big), offset=9 * 2**30, limit=1024)}, lambda a, _: "needle here" in a)
    print(f"\nserver memory at the end: {server.memory()} MB"); results.append(dict(test="Server memory, MB", tool="uview server", value=server.memory()))
    server.stop()
finally: shutil.rmtree(tmp, ignore_errors=True)
if args.json: Path(args.json).write_text(json.dumps(dict(seed=args.seed, results=results), indent=1))
sys.exit(1 if any(r.get("wrong") and r["tool"].startswith("uview") for r in results) else 0)
