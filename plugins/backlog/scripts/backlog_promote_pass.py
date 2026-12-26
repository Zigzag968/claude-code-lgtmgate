"""`backlog_cli.py promote-pass`: one pass that promotes the qualified inbox issues of the repo to ready. Stdlib only.

Dry run unless `--apply`. The pass lists the open inbox issues with REST only (never GraphQL), and for each one
asks the same deterministic check as `set` (`backlog_promote.check_promotion`) plus two conditions of its own:
the issue carries an agent executor label, and no open pull request names it. The promotion itself is the
existing `set --status <ready role> --apply` code path (journal line before the write, mode gate unchanged): this module
writes no label and no status by itself. It never promotes in mode `off` or `propose`, and never sets `nightly`
(no path of the plugin does).

A checkbox is typed by whoever wrote the issue, so a promotion decided on the check alone can be forged by an
agent that files an issue and promotes it in the same session. Three guards make that harder; none removes it:

* seasoning: a local state file (`<project>/.claude/.backlog-snapshots/promote-pass-state.json`) keeps
  `{body_sha256, first_seen}` per issue. An issue is promotable only when a pass of an EARLIER UTC day recorded it
  with the same body hash. The first sight, a changed body, or a record made today only records.
* author: REST shows who created an issue, when it was last updated and the actor of its events, but it does not
  show body edits. The pass refuses an issue that was updated today while the authenticated login created it or
  made its last event, and an issue the local journal shows as touched today. With one shared account for people
  and agents this means "no activity today"; it cannot tell two sessions of the same account apart (only a
  separate account or app for the agents can).
* cap: at most `promote_cap` promotions per repo and per UTC day (default 10), counted in `set-journal.jsonl`
  (manual promotions included). The rest is deferred.

The digest names issues by number and codes only: never any issue text.
"""

from __future__ import annotations

import argparse
import contextlib
import hashlib
import io
import json
import os
import re
import tempfile
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Dict, List, Optional, Set, Tuple

import backlog_set
from backlog_common import is_intake, label_names, printable
from backlog_gate import RefusedError, stage_one
from backlog_promote import check_promotion
from backlog_snapshot import project_dir_of

TAG = "promote-pass"
STATE_FILE = "promote-pass-state.json"
JOURNAL_FILE = "set-journal.jsonl"
STATE_VERSION = 1
MAX_SCAN = 300  # inbox issues examined per pass; the rest is deferred (`scan-limit`)
MAX_GH_CALLS = 4 + 4 * MAX_SCAN
REASON = "promote-pass"


@dataclass
class Digest:
    repo: str
    day: str
    apply: bool
    cap: int
    actor: Optional[str]
    promoted_before: int = 0
    scanned: int = 0
    promoted: List[int] = field(default_factory=list)
    refused: List[Tuple[int, List[str]]] = field(default_factory=list)
    deferred: List[Tuple[int, str]] = field(default_factory=list)
    recorded: List[Tuple[int, str]] = field(default_factory=list)

    def as_dict(self) -> dict:
        return {
            "repo": self.repo, "day": self.day, "apply": self.apply, "cap": self.cap, "actor": self.actor,
            "promoted_before": self.promoted_before, "scanned": self.scanned,
            "promoted": list(self.promoted),
            "refused": [{"issue": n, "codes": list(codes)} for n, codes in self.refused],
            "deferred": [{"issue": n, "reason": reason} for n, reason in self.deferred],
            "recorded": [{"issue": n, "reason": reason} for n, reason in self.recorded],
        }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="backlog_cli.py promote-pass",
        allow_abbrev=False,
        description="Promote the qualified inbox issues to ready through `set` (dry run unless --apply). Needs "
        "`promotion: checked`; --apply needs mode write-supervised or free and `repo:`.",
    )
    parser.add_argument("--apply", action="store_true", help="write (state file, then `set --status <ready role> --apply`)")
    parser.add_argument("--format", choices=("both", "text", "json"), default="both", help="digest format (default both)")
    parser.add_argument("--repo", help="OWNER/NAME: an assertion that must match `repo:` of the config, never a selector")
    return parser


# --- local state and journal ---------------------------------------------------------------------------


def _directory(cfg) -> Path:
    return project_dir_of(cfg) / ".claude" / ".backlog-snapshots"


def load_state(path: Path) -> Dict[str, dict]:
    """`issue number (str) -> {body_sha256, first_seen}`. A missing, unreadable or malformed file is an empty state
    (everything is then a first sight, which never promotes)."""
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    issues = data.get("issues") if isinstance(data, dict) and data.get("version") == STATE_VERSION else None
    if not isinstance(issues, dict):
        return {}
    return {
        str(key): {"body_sha256": value["body_sha256"], "first_seen": value["first_seen"]}
        for key, value in issues.items()
        if isinstance(value, dict) and isinstance(value.get("body_sha256"), str) and isinstance(value.get("first_seen"), str)
    }


def save_state(path: Path, issues: Dict[str, dict]) -> None:
    path = Path(path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".promote-pass-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump({"version": STATE_VERSION, "issues": issues}, handle, sort_keys=True, indent=1)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, str(path))
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


def journal_today(path: Path, day: str) -> Tuple[int, Set[int]]:
    """From `set-journal.jsonl`: (promotions applied on `day`, issues any `set` line touched on `day`). A promotion
    is an `intent` line that carries a promotion record, followed by an `applied` line of the same issue. An
    unreadable line is skipped."""
    promoted = 0
    touched: Set[int] = set()
    pending: Set[int] = set()
    try:
        lines = Path(path).read_text(encoding="utf-8").splitlines()
    except OSError:
        return 0, touched
    for line in lines:
        try:
            entry = json.loads(line)
            issue = int(entry["issue"])
        except (ValueError, KeyError, TypeError):
            continue
        if not isinstance(entry, dict):
            continue
        today = str(entry.get("at", ""))[:10] == day
        if today:
            touched.add(issue)
        if entry.get("status") == "intent":
            if isinstance(entry.get("promotion"), dict):
                pending.add(issue)
            else:
                pending.discard(issue)
        elif entry.get("status") == "applied" and issue in pending:
            pending.discard(issue)
            if today:
                promoted += 1
        elif entry.get("status") in ("partial", "failed"):
            pending.discard(issue)
    return promoted, touched


# --- the read model ------------------------------------------------------------------------------------


def _body_hash(body) -> str:
    return hashlib.sha256((body if isinstance(body, str) else "").encode("utf-8")).hexdigest()


def _view(entry: dict) -> dict:
    """The REST entry in the shape `check_promotion` and `is_intake` read."""
    status = entry.get("status")
    return {
        "number": entry["number"],
        "state": "OPEN",
        "labels": [{"name": label["name"]} for label in entry.get("labels") or [] if isinstance(label, dict) and label.get("name")],
        "body": entry.get("body"),
        "nativeStatus": status.get("name") if isinstance(status, dict) else None,
    }


def linked_prs(prs: List[dict], number: int) -> List[int]:
    """Open pull requests that name the issue: `#N` in the title or text, or `issue-N` in the head branch. Wide on
    purpose (an extra refusal costs a day, a miss starts a second run on the same issue)."""
    mention = re.compile(r"(?<![\w/])#%d(?!\d)" % number)
    branch = re.compile(r"issue[-_/]?%d(?!\d)" % number)
    found = []
    for pr in prs:
        ref = ((pr.get("head") or {}).get("ref")) if isinstance(pr.get("head"), dict) else ""
        if mention.search(str(pr.get("title") or "")) or mention.search(str(pr.get("body") or "")) or branch.search(str(ref or "")):
            found.append(int(pr["number"]))
    return found


def _day(stamp) -> str:
    return str(stamp or "")[:10]


def _author_codes(gh, entry: dict, actor: Optional[str], day: str, touched: Set[int]) -> List[str]:
    codes: List[str] = []
    number = entry["number"]
    if number in touched:
        codes.append("author-guard:journal-touched-today")
    if actor is None:
        codes.append("author-guard:actor-unknown")
        return codes
    if _day(entry.get("updated_at")) == day:
        creator = (entry.get("user") or {}).get("login") if isinstance(entry.get("user"), dict) else None
        last = creator
        events = gh.fetch_issue_events(number)
        if events and isinstance(events[-1], dict) and isinstance(events[-1].get("actor"), dict):
            last = events[-1]["actor"].get("login") or creator
        if actor in (creator, last):
            codes.append("author-guard:touched-today-by-actor")
    return codes


def _promote_one(cfg, number: int, set_gh, apply_runner) -> Tuple[bool, str]:
    """`set --status <ready role> --apply` of one issue; (ok, last printed line)."""
    ready = cfg.role_label("ready").partition(":")[2]
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = backlog_set.main(
            ["--issue", str(number), "--status", ready, "--apply", "--reason", REASON],
            cfg, gh=set_gh() if set_gh else None, apply_runner=apply_runner,
        )
    lines = [line for line in out.getvalue().splitlines() if line.strip()]
    return rc == 0, printable(lines[-1])[:200] if lines else ""


@dataclass
class _Ctx:
    """What one pass knows once, shared by the per-issue decisions."""

    day: str
    stamp: str
    actor: Optional[str]
    touched: Set[int]
    prs: List[dict]
    state: Dict[str, dict]
    new_state: Dict[str, dict] = field(default_factory=dict)


def _season(entry: dict, ctx: _Ctx, digest: Digest) -> bool:
    """Record the issue, and say whether a pass of an EARLIER day already recorded this exact body."""
    number = entry["number"]
    sha = _body_hash(entry.get("body"))
    record = ctx.state.get(str(number))
    if record is None or record["body_sha256"] != sha:
        ctx.new_state[str(number)] = {"body_sha256": sha, "first_seen": ctx.stamp}
        digest.recorded.append((number, "first-seen" if record is None else "body-changed"))
        return False
    ctx.new_state[str(number)] = record
    if _day(record["first_seen"]) >= ctx.day:
        digest.deferred.append((number, "seasoning:recorded-today"))
        return False
    return True


def _judge(cfg, gh, entry: dict, view: dict, ctx: _Ctx) -> List[str]:
    """Every miss of an issue that passed seasoning: the promotion check plus the author guard."""
    view["blockedBy"] = gh.fetch_blocked_by(entry["number"])
    after = {name for name in label_names(view) if not name.startswith("status:")} | {cfg.role_label("ready")}
    return list(check_promotion(view, after, cfg).codes) + _author_codes(gh, entry, ctx.actor, ctx.day, ctx.touched)


def _handle(cfg, gh, entry: dict, ctx: _Ctx, digest: Digest, apply: bool, set_gh, apply_runner) -> None:
    number = entry["number"]
    view = _view(entry)
    if not label_names(view) & set(cfg.role_labels("agent")):
        digest.refused.append((number, ["no-agent-executor"]))
        return
    pulls = linked_prs(ctx.prs, number)
    if pulls:
        digest.refused.append((number, ["open-pr:%d" % n for n in pulls]))
        return
    if not _season(entry, ctx, digest):
        return
    codes = _judge(cfg, gh, entry, view, ctx)
    if codes:
        digest.refused.append((number, codes))
    elif digest.promoted_before + len(digest.promoted) >= cfg.promote_cap:
        digest.deferred.append((number, "cap"))
    elif not apply:
        digest.promoted.append(number)
    else:
        ok, last = _promote_one(cfg, number, set_gh, apply_runner)
        if ok:
            digest.promoted.append(number)
            ctx.new_state.pop(str(number), None)
        else:
            digest.refused.append((number, ["set-refused: " + last]))


def run_pass(cfg, gh, *, apply: bool, now: datetime, set_gh: Optional[Callable] = None, apply_runner=None) -> Digest:
    day = now.strftime("%Y-%m-%d")
    directory = _directory(cfg)
    state_path, journal_path = directory / STATE_FILE, directory / JOURNAL_FILE
    entries = gh.fetch_rest_open_issues()
    prs = gh.fetch_rest_open_prs()
    actor = gh.fetch_actor()
    promoted_before, touched = journal_today(journal_path, day)
    digest = Digest(cfg.repo or "", day, apply, cfg.promote_cap, actor, promoted_before)
    ctx = _Ctx(day, now.strftime("%Y-%m-%dT%H:%M:%SZ"), actor, touched, prs, load_state(state_path))

    inbox = sorted((e for e in entries if is_intake(_view(e), cfg)), key=lambda e: e["number"])
    digest.scanned = len(inbox)
    for position, entry in enumerate(inbox):
        if position >= MAX_SCAN:
            digest.deferred.append((entry["number"], "scan-limit"))
        else:
            _handle(cfg, gh, entry, ctx, digest, apply, set_gh, apply_runner)
    if apply:
        save_state(state_path, ctx.new_state)
    return digest


# --- rendering and entry point -------------------------------------------------------------------------


def render_text(digest: Digest) -> str:
    verb = "promoted" if digest.apply else "would-promote"
    lines = ["[%s] repo=%s day=%s apply=%s cap=%d promoted-today-before=%d scanned=%d actor=%s" % (
        TAG, printable(digest.repo), digest.day, "yes" if digest.apply else "no", digest.cap,
        digest.promoted_before, digest.scanned, printable(digest.actor or "unknown"))]
    lines.append("[%s] %s (%d): %s" % (TAG, verb, len(digest.promoted), " ".join("#%d" % n for n in digest.promoted) or "-"))
    lines.append("[%s] refused (%d): %s" % (TAG, len(digest.refused), "; ".join(
        "#%d %s" % (n, ",".join(printable(c) for c in codes)) for n, codes in digest.refused) or "-"))
    lines.append("[%s] deferred (%d): %s" % (TAG, len(digest.deferred), "; ".join(
        "#%d %s" % (n, reason) for n, reason in digest.deferred) or "-"))
    lines.append("[%s] recorded (%d): %s" % (TAG, len(digest.recorded), "; ".join(
        "#%d %s" % (n, reason) for n, reason in digest.recorded) or "-"))
    if not digest.apply:
        lines.append("[%s] dry-run only: nothing was written (add --apply)" % TAG)
    return "\n".join(lines)


def _refuse(text: str) -> int:
    print("[%s] refused: %s" % (TAG, text))
    return 1


def main(argv: List[str], cfg, gh=None, apply_runner=None, now: Optional[datetime] = None, set_gh=None) -> int:
    from backlog_common import repo_assertion_error

    args = build_parser().parse_args(argv)
    error = repo_assertion_error(cfg, args.repo)
    if error:
        return _refuse(error)
    if cfg.promotion != "checked":
        return _refuse("promotion-off: the pass promotes only for a repo with `promotion: checked`")
    if args.apply:
        try:
            stage_one(cfg, True)  # mode write-supervised or free, `repo:` set: checked before any read
        except RefusedError as exc:
            return _refuse(printable(exc))
    if gh is None:
        from backlog_gh import Gh

        gh = Gh(cfg, max_calls=MAX_GH_CALLS)
    try:
        digest = run_pass(cfg, gh, apply=args.apply, now=now or datetime.now(timezone.utc),
                          set_gh=set_gh, apply_runner=apply_runner)
    except (RuntimeError, ValueError, KeyError, TypeError, OSError, RefusedError) as exc:
        print("[%s] error: %s" % (TAG, printable(exc)))
        return 1
    if args.format in ("both", "text"):
        print(render_text(digest))
    if args.format in ("both", "json"):
        print(("[%s] json: " % TAG if args.format == "both" else "") + json.dumps(digest.as_dict(), sort_keys=True))
    return 0
