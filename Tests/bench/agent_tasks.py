# /// script
# requires-python = ">=3.11"
# dependencies = ["openpyxl==3.1.5", "python-docx", "python-pptx", "pymupdf"]
# ///
"""Does an agent finish sooner, and answer right, when it has uview?

    uv run Tests/bench/agent_tasks.py [--rounds 5] [--model haiku] [--json OUT]

The same question goes to Claude Code twice: with its own tools (Bash, Read, Glob, Grep), and with those plus uview.
Both get the same prompt, which never mentions uview. Files and answers are new and random on every run, both sides are
mixed in random order, three at a time, and an answer counts only if it contains the exact random value. Runs that failed are counted
as wrong and left out of the medians. Its own tools do better where pdftotext, pandoc or Python libraries are installed,
so the ones found are printed. Under `uv run` they include this script's own Python libraries, which helps them. Uses your Claude account.
"""
import argparse, json, os, random, shutil, statistics, string, subprocess, tempfile, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import docx, openpyxl, pptx, pymupdf

ap = argparse.ArgumentParser(); ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--model", default="haiku"); ap.add_argument("--json"); ap.add_argument("--uview")
args = ap.parse_args(); rng = random.SystemRandom(); repo = Path(__file__).resolve().parents[2]
UVIEW = args.uview or subprocess.check_output(["swift", "build", "-c", "release", "--show-bin-path"], text=True, cwd=repo).strip() + "/uview"
word = lambda n=7: "".join(rng.choices(string.ascii_lowercase, k=n))
code = lambda: f"{word(4)}-{rng.randrange(10**5, 10**6)}"

def make(d):
    folders = [d]
    for _ in range(150): f = rng.choice(folders) / word(); f.mkdir(); folders.append(f)
    for f in folders:
        for _ in range(12): (f / f"{word()} {word(5)}.txt").write_text(word(200))
    put = lambda name: rng.choice(folders[1:]) / name
    tasks = []
    boat, secret = word(), code(); wb = openpyxl.Workbook(); wb.active.title = "Summary"; wb.active.append(["see Berths"]); ws = wb.create_sheet("Berths"); ws.append(["Boat", "Length", "Permit"])
    rows = [[word(), rng.randrange(5, 40), code()] for _ in range(1500)]; rows[rng.randrange(700, 1400)] = [boat, 12, secret]; [ws.append(r) for r in rows]
    n = word(); wb.save(put(f"{n} harbour.xlsx")); tasks.append(("Excel", f"In the spreadsheet whose name contains '{n}', what is the Permit of the boat {boat}?", secret))
    secret, n, who = code(), word(), word(); x = docx.Document(); [x.add_paragraph(" ".join(word() for _ in range(40))) for _ in range(120)]; x.add_paragraph(f"The access code for {who} is {secret}."); [x.add_paragraph(" ".join(word() for _ in range(40))) for _ in range(60)]
    x.save(put(f"{n} minutes.docx")); tasks.append(("Word", f"In the Word document whose name contains '{n}', what is the access code for {who}?", secret))
    secret, n = code(), word(); x = pptx.Presentation(); at = rng.randrange(8, 20)
    for i in range(24): s = x.slides.add_slide(x.slide_layouts[1]); s.shapes.title.text = f"{word()} {word()}"; s.placeholders[1].text = f"Budget line {secret}" if i == at else " ".join(word() for _ in range(25))
    x.save(put(f"{n} deck.pptx")); tasks.append(("PowerPoint", f"One slide of the presentation whose name contains '{n}' has a budget line. What is its value?", secret))
    secret, n, who = code(), word(), word(); x = pymupdf.open(); at = rng.randrange(15, 28)
    for i in range(30): ls = [" ".join(word(6) for _ in range(9)) for _ in range(35)]; ls[20] = f"Invoice for {who}: {secret}" if i == at else ls[20]; x.new_page().insert_text((50, 60), ls, fontsize=10)
    x.save(put(f"{n} invoices.pdf")); tasks.append(("PDF", f"In the PDF whose name contains '{n}', what is the invoice number for {who}?", secret))
    secret, n, who = code(), word(), word(); rows = [f"{word()},{rng.randrange(99)},{code()}" for _ in range(2000)]; rows[rng.randrange(900, 1900)] = f"{who},7,{secret}"
    put(f"{n} list.csv").write_text("name,count,ticket\n" + "\n".join(rows)); tasks.append(("CSV", f"In the CSV file whose name contains '{n}', what is the ticket of {who}?", secret))
    return tasks

def ask(job):
    side, d, (kind, question, secret) = job
    servers = {"uview": {"command": UVIEW, "args": ["mcp"]}} if side == "with uview" else {}
    allowed = "Bash,Read,Glob,Grep" + (",mcp__uview__find_files,mcp__uview__read_file" if servers else "")
    t = time.perf_counter()
    try:
        p = subprocess.run(["claude", "-p", f"{question} The file is somewhere under {d}. Reply with the value only.", "--model", args.model, "--output-format", "json", "--strict-mcp-config",
            "--mcp-config", json.dumps({"mcpServers": servers}), "--tools", "Bash,Read,Glob,Grep", "--allowedTools", allowed, "--setting-sources", "", "--no-session-persistence"],
            cwd=d, capture_output=True, text=True, timeout=150, stdin=subprocess.DEVNULL)
        r = json.loads(p.stdout)
    except Exception as e: r = dict(failed=True, result=f"{type(e).__name__} {str(e)[:200]}")
    u = r.get("usage", {})
    return dict(failed=r.get("failed", False) or r.get("is_error", False), side=side, kind=kind, right=secret in str(r.get("result")), seconds=round(time.perf_counter() - t, 1), turns=r.get("num_turns", 0), dollars=r.get("total_cost_usd", 0),
                tokens=sum(u.get(k, 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens")), said=str(r.get("result"))[:160])

tmp = Path(os.path.realpath(tempfile.mkdtemp(prefix="uview-agents-")))
try:
    jobs = []
    for i in range(args.rounds):
        d = tmp / str(i); d.mkdir(); jobs += [(side, d, t) for t in make(d) for side in ("own tools", "with uview")]
    rng.shuffle(jobs)
    with ThreadPoolExecutor(3) as pool: done = list(pool.map(ask, jobs))
finally: shutil.rmtree(tmp, ignore_errors=True)
have = [t for t in ("pdftotext", "pandoc", "rg", "fd") if shutil.which(t)] + [m for m in ("openpyxl", "docx", "pptx", "pypdf") if subprocess.run(["python3", "-c", f"import {m}"], capture_output=True).returncode == 0]
print("own tools could also use:", ", ".join(have) or "none of the usual converters", "· model:", args.model)
print(f"{'':12}{'':12}{'right':>8}{'seconds':>9}{'turns':>7}{'tokens':>9}{'cost':>9}   (medians)")
for kind in ["Excel", "Word", "PowerPoint", "PDF", "CSV", "All"]:
    for side in ("own tools", "with uview"):
        r = [x for x in done if x["side"] == side and kind in (x["kind"], "All")]; ok = [x for x in r if not x["failed"]]; m = lambda k: statistics.median([x[k] for x in ok] or [0])
        print(f"{kind:12}{side:12}{sum(x['right'] for x in r):>4}/{len(r):<3}{m('seconds'):>9.1f}{m('turns'):>7.0f}{m('tokens'):>9.0f}{m('dollars'):>9.4f}")
for x in done:
    if not x["right"]: print("WRONG", x["side"], x["kind"], x["said"])
if args.json: Path(args.json).write_text(json.dumps(done, indent=1))
